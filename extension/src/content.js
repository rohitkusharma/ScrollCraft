// File: extension/src/content.js (Module: ScrollCraftContentScript)
// Injected across web pages and iframes to provide:
//   1. Windows-style middle-click & shortcut/popup auto-scroll with an isolated Shadow DOM reticle.
//   2. Heuristic Trackpad vs. Mouse wheel inversion, per-device speed scaling, and 120Hz rAF smoothing.
//   3. Smart passthrough on interactive controls (links, buttons, inputs, tabs) and per-site exclusions.

(function initScrollCraftContent() {
  "use strict";

  // Guard against duplicate execution in the same document context.
  if (window.__scrollCraftContentLoaded) return;
  window.__scrollCraftContentLoaded = true;

  const math = globalThis.ScrollCraftMath;
  if (!math) return;

  const STORAGE_KEY = "settings";
  let settings = math.mergeSettings(null);
  let settingsHydrated = false;
  let isExcludedSite = math.isHostnameExcluded(window.location.hostname, settings.excludedDomains);

  // --- Auto-scroll state machine variables ---
  // mode: "idle" | "pending" | "holdActive" | "stickyActive"
  let mode = "idle";
  let anchorX = 0;
  let anchorY = 0;
  let currentX = 0;
  let currentY = 0;
  let lastPointerX = null;
  let lastPointerY = null;
  let pressTimeMs = 0;
  let holdTimerId = null;
  let scrollAnchorNode = null;
  let scrollTargetX = null;
  let scrollTargetY = null;
  let suppressedMouseUpButton = null;
  let suppressContextMenuOnce = false;

  // --- Continuous auto-scroll rAF state ---
  let autoRafId = null;
  let lastAutoFrameMs = 0;
  let autoRemX = 0;
  let autoRemY = 0;
  let lastDirection = "idle";

  // --- Heuristic wheel classification, container cache, & smoothing state ---
  const wheelClassifier = math.createWheelClassifier();
  const overflowStyleCache = new WeakMap();
  let isWheelListenerAttached = false;
  let cachedWheelTarget = null;
  let cachedScrollableNode = null;
  let cachedWheelAtMs = 0;
  let directWheelTarget = null;
  let directWheelX = 0;
  let directWheelY = 0;
  let directWheelRafId = null;
  let smoothTarget = null;
  let smoothQueueX = 0;
  let smoothQueueY = 0;
  let smoothRafId = null;
  let lastSmoothFrameMs = 0;

  // --- Shadow DOM floating origin reticle elements ---
  let reticleHost = null;
  let reticleShadow = null;
  let reticleSvg = null;
  let arrowEls = {};

  /**
   * Returns the root viewport scrolling element for the active document.
   */
  function getDocumentScroller() {
    return document.scrollingElement || document.documentElement || document.body;
  }

  /**
   * Scrolls `el` cleanly via `window.scrollBy` when targeting the viewport scroller or `el.scrollBy` otherwise.
   */
  function performScrollBy(el, dx, dy) {
    if (!el || (dx === 0 && dy === 0)) return;
    if (el === getDocumentScroller()) {
      window.scrollBy({ left: dx, top: dy, behavior: "instant" });
    } else {
      el.scrollBy({ left: dx, top: dy, behavior: "instant" });
    }
  }

  /**
   * Returns `false` if CSS `overflow-x`/`overflow-y` disables viewport scrolling (`hidden` / `clip`).
   */
  function isViewportAxisOverflowAllowed(axis) {
    const html = document.documentElement;
    const body = document.body;
    const prop = axis === "x" ? "overflowX" : "overflowY";
    if (html) {
      const htmlOverflow = window.getComputedStyle(html)[prop];
      if (htmlOverflow === "hidden" || htmlOverflow === "clip") return false;
      if (htmlOverflow === "auto" || htmlOverflow === "scroll" || htmlOverflow === "overlay") return true;
    }
    if (body) {
      const bodyOverflow = window.getComputedStyle(body)[prop];
      if (bodyOverflow === "hidden" || bodyOverflow === "clip") return false;
    }
    return true;
  }

  /**
   * Checks whether `target` can accept scroll offsets along X or Y axes, caching CSS `overflow`
   * lookups briefly per element to avoid `getComputedStyle` layout thrashing at 120 Hz.
   */
  function getScrollCapabilities(el) {
    if (!el || el === document || el === window) {
      return { canX: false, canY: false };
    }
    const docEl = getDocumentScroller();
    if (el === docEl) {
      return {
        canX: el.scrollWidth > el.clientWidth + 4 && isViewportAxisOverflowAllowed("x"),
        canY: el.scrollHeight > el.clientHeight + 1 && isViewportAxisOverflowAllowed("y"),
      };
    }

    const now = performance.now();
    let cached = overflowStyleCache.get(el);
    if (!cached || now - cached.atMs > 400) {
      const style = window.getComputedStyle(el);
      cached = { ox: style.overflowX, oy: style.overflowY, atMs: now };
      overflowStyleCache.set(el, cached);
    }

    const xAllowed = cached.ox === "auto" || cached.ox === "scroll" || cached.ox === "overlay";
    const yAllowed = cached.oy === "auto" || cached.oy === "scroll" || cached.oy === "overlay";
    return {
      canX: xAllowed && el.scrollWidth > el.clientWidth + 4,
      canY: yAllowed && el.scrollHeight > el.clientHeight + 1,
    };
  }

  /**
   * Walks up DOM ancestors (and Shadow DOM hosts) to locate the nearest scrollable container for a specific axis (`"x"` or `"y"`).
   */
  function findAxisScrollTarget(startNode, axis) {
    let node = startNode && startNode.nodeType === Node.TEXT_NODE ? startNode.parentElement : startNode;
    const docEl = getDocumentScroller();

    while (node && node !== document && node !== document.documentElement) {
      if (node instanceof Element) {
        const cap = getScrollCapabilities(node);
        if ((axis === "x" && cap.canX) || (axis === "y" && cap.canY)) {
          return node;
        }
      }
      if (node.parentNode) {
        node = node.parentNode;
      } else if (node instanceof ShadowRoot && node.host) {
        node = node.host;
      } else {
        break;
      }
    }

    if (axis === "x") {
      if (docEl && docEl.scrollWidth > docEl.clientWidth + 1) return docEl;
      if (document.body && document.body.scrollWidth > document.body.clientWidth + 1) return document.body;
      if (document.documentElement && document.documentElement.scrollWidth > document.documentElement.clientWidth + 1) {
        return document.documentElement;
      }
    }

    return docEl;
  }

  /**
   * Determines whether an element in `composedPath` is an interactive link, tab, button, or text field
   * whose middle-click should pass through untouched to the browser/page.
   */
  function isPassthroughTarget(event) {
    const path = typeof event.composedPath === "function" ? event.composedPath() : [event.target];
    for (const node of path) {
      if (!(node instanceof Element)) continue;
      const tag = node.tagName;
      if (
        (tag === "A" && node.hasAttribute("href")) ||
        (tag === "AREA" && node.hasAttribute("href")) ||
        tag === "BUTTON" ||
        tag === "INPUT" ||
        tag === "TEXTAREA" ||
        tag === "SELECT" ||
        tag === "SUMMARY" ||
        tag === "VIDEO" ||
        tag === "AUDIO"
      ) {
        return true;
      }
      if (node.isContentEditable) {
        return true;
      }
      const role = node.getAttribute("role");
      if (role === "link" || role === "tab" || role === "button") {
        return true;
      }
    }
    return false;
  }

  /**
   * Checks whether `el` still has room to scroll in the direction of `dx` or `dy`.
   */
  function canScrollDelta(el, dx, dy) {
    if (!el) return false;
    const eps = 0.5;
    if (dy < 0 && el.scrollTop > eps) return true;
    if (dy > 0 && el.scrollTop + el.clientHeight < el.scrollHeight - eps) return true;
    if (dx < 0 && el.scrollLeft > eps) return true;
    if (dx > 0 && el.scrollLeft + el.clientWidth < el.scrollWidth - eps) return true;
    return false;
  }

  /**
   * Scrolls the nearest scrollable ancestor that still has scroll room, chaining outward like native scroll,
   * while caching recent container lookups to avoid repeated `getComputedStyle` style recalculations.
   */
  function applyWheelWithChaining(startNode, dx, dy) {
    const now = performance.now();
    const docEl = getDocumentScroller();

    if (
      startNode &&
      startNode === cachedWheelTarget &&
      cachedScrollableNode &&
      cachedScrollableNode.isConnected &&
      now - cachedWheelAtMs < 240
    ) {
      const cachedCap = getScrollCapabilities(cachedScrollableNode);
      const axisAllowed = (dx === 0 || cachedCap.canX) && (dy === 0 || cachedCap.canY);
      if (axisAllowed && canScrollDelta(cachedScrollableNode, dx, dy)) {
        cachedWheelAtMs = now;
        performScrollBy(cachedScrollableNode, dx, dy);
        return;
      }
      // Only skip ancestor walk at viewport boundary if no requested axis still belongs to an inner scroller.
      if (cachedScrollableNode === docEl && dx === 0) {
        cachedWheelAtMs = now;
        return;
      }
    }

    let node = startNode && startNode.nodeType === Node.TEXT_NODE ? startNode.parentElement : startNode;

    while (node && node !== document && node !== document.documentElement) {
      if (node instanceof Element) {
        const cap = getScrollCapabilities(node);
        const allowX = cap.canX ? dx : 0;
        const allowY = cap.canY ? dy : 0;
        if ((allowX !== 0 || allowY !== 0) && canScrollDelta(node, allowX, allowY)) {
          cachedWheelTarget = startNode;
          cachedScrollableNode = node;
          cachedWheelAtMs = now;
          performScrollBy(node, allowX, allowY);
          return;
        }
      }
      if (node.parentNode) {
        node = node.parentNode;
      } else if (node instanceof ShadowRoot && node.host) {
        node = node.host;
      } else {
        break;
      }
    }

    if (docEl) {
      cachedWheelTarget = startNode;
      cachedScrollableNode = docEl;
      cachedWheelAtMs = now;
      performScrollBy(docEl, dx, dy);
    }
  }

  /**
   * Lazily creates the closed Shadow DOM host and vector SVG representing ScrollCraft's reticle HUD.
   */
  function ensureReticleDOM() {
    if (reticleHost && reticleHost.isConnected) return;

    const mountRoot = document.documentElement || document.body;
    if (!mountRoot) return;

    reticleHost = document.createElement("div");
    reticleHost.setAttribute("data-scrollcraft-reticle", "true");
    reticleHost.style.cssText =
      "all: initial; position: fixed; top: 0; left: 0; width: 0; height: 0; " +
      "pointer-events: none; z-index: 2147483647; overflow: visible;";

    reticleShadow = reticleHost.attachShadow({ mode: "closed" });

    const style = document.createElement("style");
    style.textContent = `
      .sc-reticle {
        position: fixed;
        pointer-events: none;
        transform: translate(-50%, -50%);
        filter: drop-shadow(0 2px 6px rgba(0, 0, 0, 0.45));
        user-select: none;
      }
      .sc-arrow {
        fill: rgba(255, 255, 255, 0.45);
        transition: fill 70ms ease;
      }
      .sc-arrow.active {
        fill: #22d3ee;
      }
    `;

    // Build centered 30x30 coordinate SVG scaled dynamically via width/height attributes.
    const svgNS = "http://www.w3.org/2000/svg";
    reticleSvg = document.createElementNS(svgNS, "svg");
    reticleSvg.setAttribute("class", "sc-reticle");
    reticleSvg.setAttribute("viewBox", "0 0 30 30");

    const bgCircle = document.createElementNS(svgNS, "circle");
    bgCircle.setAttribute("cx", "15");
    bgCircle.setAttribute("cy", "15");
    bgCircle.setAttribute("r", "14.2");
    bgCircle.setAttribute("fill", "rgba(22, 24, 30, 0.88)");
    bgCircle.setAttribute("stroke", "rgba(255, 255, 255, 0.45)");
    bgCircle.setAttribute("stroke-width", "1");

    const centerDot = document.createElementNS(svgNS, "circle");
    centerDot.setAttribute("cx", "15");
    centerDot.setAttribute("cy", "15");
    centerDot.setAttribute("r", "2.3");
    centerDot.setAttribute("fill", "rgba(255, 255, 255, 0.95)");

    function makeArrow(points) {
      const poly = document.createElementNS(svgNS, "polygon");
      poly.setAttribute("class", "sc-arrow");
      poly.setAttribute("points", points);
      return poly;
    }

    arrowEls = {
      up: makeArrow("15,3.4 18.1,7.5 11.9,7.5"),
      down: makeArrow("15,26.6 18.1,22.5 11.9,22.5"),
      left: makeArrow("3.4,15 7.5,11.9 7.5,18.1"),
      right: makeArrow("26.6,15 22.5,11.9 22.5,18.1"),
    };

    reticleSvg.append(bgCircle, centerDot, arrowEls.up, arrowEls.down, arrowEls.left, arrowEls.right);
    reticleShadow.append(style, reticleSvg);
    mountRoot.appendChild(reticleHost);
  }

  /**
   * Positions, sizes, and displays the Shadow DOM origin reticle at `(x, y)` viewport coordinates.
   */
  function showReticle(x, y) {
    if (!settings.showReticle) return;
    ensureReticleDOM();
    if (!reticleSvg) return;

    const size = settings.reticleSize;
    reticleSvg.setAttribute("width", String(size));
    reticleSvg.setAttribute("height", String(size));
    reticleSvg.style.left = `${Math.round(x)}px`;
    reticleSvg.style.top = `${Math.round(y)}px`;
    reticleSvg.style.display = "block";

    const verticalOnly = settings.scrollAxes === "verticalOnly";
    arrowEls.left.style.display = verticalOnly ? "none" : "block";
    arrowEls.right.style.display = verticalOnly ? "none" : "block";
    updateReticleDirection("idle");
  }

  /**
   * Updates directional arrow highlights (`#22d3ee`) as auto-scroll direction changes.
   */
  function updateReticleDirection(direction) {
    if (!arrowEls.up) return;
    arrowEls.up.classList.toggle("active", direction === "up" || direction === "upLeft" || direction === "upRight");
    arrowEls.down.classList.toggle(
      "active",
      direction === "down" || direction === "downLeft" || direction === "downRight"
    );
    arrowEls.left.classList.toggle("active", direction === "left" || direction === "upLeft" || direction === "downLeft");
    arrowEls.right.classList.toggle(
      "active",
      direction === "right" || direction === "upRight" || direction === "downRight"
    );
  }

  /**
   * Hides the reticle SVG overlay cleanly without tearing down the host.
   */
  function hideReticle() {
    if (reticleSvg) {
      reticleSvg.style.display = "none";
    }
  }

  /**
   * Clears any active hold timer without changing mode.
   */
  function clearHoldTimer() {
    if (holdTimerId !== null) {
      window.clearTimeout(holdTimerId);
      holdTimerId = null;
    }
  }

  /**
   * Stops the `requestAnimationFrame` auto-scroll loop and resets remainder accumulators.
   */
  function stopAutoLoop() {
    if (autoRafId !== null) {
      window.cancelAnimationFrame(autoRafId);
      autoRafId = null;
    }
    lastAutoFrameMs = 0;
    autoRemX = 0;
    autoRemY = 0;
    lastDirection = "idle";
  }

  /**
   * Immediately exits any active or pending auto-scroll state, hiding the reticle HUD.
   */
  function deactivateAutoScroll() {
    clearHoldTimer();
    stopAutoLoop();
    mode = "idle";
    scrollAnchorNode = null;
    scrollTargetX = null;
    scrollTargetY = null;
    hideReticle();
  }

  /**
   * Attempts to scroll `el` along `axis` (`"x"` or `"y"`) and reports whether scroll position actually changed.
   */
  function tryAxisScroll(el, axis, delta) {
    if (!el || delta === 0) return false;
    const docEl = getDocumentScroller();
    const dx = axis === "x" ? delta : 0;
    const dy = axis === "y" ? delta : 0;
    if (el === docEl) {
      const beforeWin = axis === "x" ? window.scrollX : window.scrollY;
      window.scrollBy({ left: dx, top: dy, behavior: "instant" });
      const afterWin = axis === "x" ? window.scrollX : window.scrollY;
      return Math.abs(afterWin - beforeWin) > 0.01;
    }
    const before = axis === "x" ? el.scrollLeft : el.scrollTop;
    el.scrollBy({ left: dx, top: dy, behavior: "instant" });
    const after = axis === "x" ? el.scrollLeft : el.scrollTop;
    return Math.abs(after - before) > 0.01;
  }

  /**
   * Applies auto-scroll delta along a single axis, chaining through ancestors and falling back to
   * a horizontal synthetic `wheel` event for custom JS/canvas horizontal views if no DOM scroller moved.
   */
  function applyAutoAxisStep(currentTarget, axis, delta) {
    if (delta === 0) return currentTarget;
    const hitNode = scrollAnchorNode || document.elementFromPoint(anchorX, anchorY);
    const target =
      currentTarget && currentTarget.isConnected
        ? currentTarget
        : findAxisScrollTarget(hitNode, axis);

    if (tryAxisScroll(target, axis, delta)) {
      return target;
    }

    // Chain outward if an inner scrollable container hit its limit along this axis.
    let node = target ? target.parentNode : null;
    while (node && node !== document && node !== document.documentElement) {
      if (node instanceof Element) {
        const cap = getScrollCapabilities(node);
        if (((axis === "x" && cap.canX) || (axis === "y" && cap.canY)) && tryAxisScroll(node, axis, delta)) {
          return target;
        }
      }
      node = node.parentNode || (node instanceof ShadowRoot ? node.host : null);
    }

    const docEl = getDocumentScroller();
    if (docEl && docEl !== target && tryAxisScroll(docEl, axis, delta)) {
      return target;
    }

    // Fallback for canvas / custom JS wheel-driven horizontal panes (e.g. spreadsheets/diagrams).
    if (axis === "x" && hitNode && typeof hitNode.dispatchEvent === "function") {
      hitNode.dispatchEvent(
        new WheelEvent("wheel", {
          bubbles: true,
          cancelable: true,
          clientX: anchorX,
          clientY: anchorY,
          deltaX: delta,
          deltaY: 0,
          deltaMode: 0,
        })
      );
    }
    return target;
  }

  /**
   * Starts the display-synchronized `requestAnimationFrame` auto-scroll loop.
   */
  function startAutoLoop() {
    if (autoRafId !== null) return;
    lastAutoFrameMs = performance.now();
    autoRemX = 0;
    autoRemY = 0;
    lastDirection = "idle";

    const step = (nowMs) => {
      if (mode !== "holdActive" && mode !== "stickyActive") {
        autoRafId = null;
        return;
      }

      // Clamp delta time to avoid huge scroll jumps after tab throttling.
      const dt = Math.min(0.05, Math.max(0, (nowMs - lastAutoFrameMs) / 1000));
      lastAutoFrameMs = nowMs;

      const verticalOnly = settings.scrollAxes === "verticalOnly";
      const velocity = math.computeVelocity({
        dx: currentX - anchorX,
        dy: currentY - anchorY,
        deadzone: settings.deadzoneRadius,
        speedMultiplier: settings.speedMultiplier,
        exponent: settings.accelerationExponent,
        verticalOnly,
      });

      if (velocity.direction !== lastDirection) {
        lastDirection = velocity.direction;
        updateReticleDirection(velocity.direction);
      }

      const dirSign = settings.reverseDirection ? -1 : 1;
      autoRemX += velocity.vx * dt * dirSign;
      autoRemY += velocity.vy * dt * dirSign;

      const moveX = Math.trunc(autoRemX);
      const moveY = Math.trunc(autoRemY);
      autoRemX -= moveX;
      autoRemY -= moveY;

      if (moveX !== 0 && !verticalOnly) {
        if (moveY !== 0 && scrollTargetX === scrollTargetY && scrollTargetX && canScrollDelta(scrollTargetX, moveX, moveY)) {
          performScrollBy(scrollTargetX, moveX, moveY);
        } else {
          scrollTargetX = applyAutoAxisStep(scrollTargetX, "x", moveX);
          if (moveY !== 0) {
            scrollTargetY = applyAutoAxisStep(scrollTargetY, "y", moveY);
          }
        }
      } else if (moveY !== 0) {
        scrollTargetY = applyAutoAxisStep(scrollTargetY, "y", moveY);
      }

      autoRafId = window.requestAnimationFrame(step);
    };

    autoRafId = window.requestAnimationFrame(step);
  }

  /**
   * Enters `.holdActive` or `.stickyActive` at `(x, y)` resolving independent X and Y scrollable targets.
   */
  function activateAutoScroll(newMode, anchorNode) {
    mode = newMode;
    const hitNode = anchorNode || scrollAnchorNode || document.elementFromPoint(anchorX, anchorY);
    scrollAnchorNode = hitNode;
    scrollTargetY = findAxisScrollTarget(hitNode, "y");
    scrollTargetX = findAxisScrollTarget(hitNode, "x");
    showReticle(anchorX, anchorY);
    startAutoLoop();
  }

  /**
   * Toggles sticky auto-scroll programmatically from the keyboard shortcut or popup button.
   */
  function toggleStickyFromCommand() {
    if (!settings.isEnabled || !settings.autoScrollEnabled || isExcludedSite) {
      deactivateAutoScroll();
      return false;
    }

    if (mode !== "idle") {
      deactivateAutoScroll();
      return false;
    }

    const x = lastPointerX !== null ? lastPointerX : window.innerWidth / 2;
    const y = lastPointerY !== null ? lastPointerY : window.innerHeight / 2;
    anchorX = x;
    anchorY = y;
    currentX = x;
    currentY = y;

    const hitEl = document.elementFromPoint(x, y);
    activateAutoScroll("stickyActive", hitEl);
    return true;
  }

  /**
   * Handles mouse button presses for middle-click trigger and left/right dismissal.
   */
  function onMouseDown(event) {
    lastPointerX = event.clientX;
    lastPointerY = event.clientY;

    // Left or right click dismisses active sticky/hold auto-scroll cleanly.
    if (event.button !== 1) {
      if (mode === "stickyActive" || mode === "holdActive") {
        suppressedMouseUpButton = event.button;
        if (event.button === 2) {
          suppressContextMenuOnce = true;
        }
        deactivateAutoScroll();
        event.preventDefault();
        event.stopPropagation();
      }
      return;
    }

    if (!settings.isEnabled || !settings.autoScrollEnabled || isExcludedSite) {
      if (mode !== "idle") deactivateAutoScroll();
      return;
    }

    // Pressing middle mouse while already scrolling cancels cleanly.
    if (mode === "stickyActive" || mode === "holdActive" || mode === "pending") {
      suppressedMouseUpButton = 1;
      deactivateAutoScroll();
      event.preventDefault();
      event.stopPropagation();
      return;
    }

    // Let links, tabs, buttons, and form controls keep standard middle-click behavior.
    if (settings.smartPassthrough && isPassthroughTarget(event)) {
      return;
    }

    // Suppress Chromium's built-in Windows auto-scroll and start ScrollCraft handling.
    event.preventDefault();
    event.stopPropagation();

    anchorX = event.clientX;
    anchorY = event.clientY;
    currentX = event.clientX;
    currentY = event.clientY;
    pressTimeMs = performance.now();
    scrollAnchorNode = event.target;

    if (settings.triggerMode === "holdOnly") {
      activateAutoScroll("holdActive", scrollAnchorNode);
      return;
    }

    mode = "pending";

    if (settings.triggerMode === "both") {
      clearHoldTimer();
      holdTimerId = window.setTimeout(() => {
        if (mode === "pending") {
          activateAutoScroll("holdActive", scrollAnchorNode);
        }
      }, settings.holdThresholdMs);
    }
  }

  /**
   * Finalizes click-to-toggle vs hold-to-scroll when a mouse button is released.
   */
  function onMouseUp(event) {
    if (suppressedMouseUpButton === event.button) {
      suppressedMouseUpButton = null;
      event.preventDefault();
      event.stopPropagation();
      return;
    }

    if (event.button !== 1) return;

    if (mode === "holdActive") {
      deactivateAutoScroll();
      event.preventDefault();
      event.stopPropagation();
      return;
    }

    if (mode === "pending") {
      clearHoldTimer();
      const elapsed = performance.now() - pressTimeMs;
      const dist = Math.hypot(event.clientX - anchorX, event.clientY - anchorY);

      if (
        settings.triggerMode === "toggleOnly" ||
        (elapsed < settings.holdThresholdMs && dist <= settings.deadzoneRadius)
      ) {
        currentX = event.clientX;
        currentY = event.clientY;
        activateAutoScroll("stickyActive", scrollAnchorNode);
      } else {
        deactivateAutoScroll();
      }
      event.preventDefault();
      event.stopPropagation();
    }
  }

  /**
   * Suppresses stray `auxclick` / `click` / `contextmenu` events right after ScrollCraft consumes a press.
   */
  function onAuxOrClick(event) {
    if (event.button === 1 && mode !== "idle") {
      event.preventDefault();
      event.stopPropagation();
    }
  }

  function onContextMenu(event) {
    if (suppressContextMenuOnce) {
      suppressContextMenuOnce = false;
      event.preventDefault();
      event.stopPropagation();
    }
  }

  /**
   * Tracks cursor displacement and promotes `.pending` drags past deadzone into `.holdActive`.
   */
  function onMouseMove(event) {
    lastPointerX = event.clientX;
    lastPointerY = event.clientY;

    if (mode === "pending") {
      if (settings.triggerMode === "both") {
        const dist = Math.hypot(event.clientX - anchorX, event.clientY - anchorY);
        if (dist > settings.deadzoneRadius) {
          clearHoldTimer();
          currentX = event.clientX;
          currentY = event.clientY;
          activateAutoScroll("holdActive", scrollAnchorNode);
        }
      }
    } else if (mode === "holdActive" || mode === "stickyActive") {
      currentX = event.clientX;
      currentY = event.clientY;
    }
  }

  /**
   * Cancels active or pending auto-scroll when the user presses `Escape`.
   */
  function onKeyDown(event) {
    if (event.key === "Escape" && mode !== "idle") {
      deactivateAutoScroll();
      event.preventDefault();
      event.stopPropagation();
    }
  }

  /**
   * Starts or continues the exponential easing `rAF` loop for smooth mouse wheel scrolling.
   */
  function enqueueSmoothWheel(targetNode, dx, dy) {
    smoothTarget = targetNode;
    smoothQueueX += dx;
    smoothQueueY += dy;

    if (smoothRafId !== null) return;
    lastSmoothFrameMs = performance.now();

    const tick = (nowMs) => {
      const remX = smoothQueueX;
      const remY = smoothQueueY;
      if (Math.abs(remX) < 0.25 && Math.abs(remY) < 0.25) {
        smoothQueueX = 0;
        smoothQueueY = 0;
        smoothRafId = null;
        return;
      }

      // Normalize exponential decay factor against ~8.33ms (120Hz) frame cadence.
      const dt = Math.min(0.05, Math.max(0.002, (nowMs - lastSmoothFrameMs) / 1000));
      lastSmoothFrameMs = nowMs;
      const factor = 1 - Math.pow(1 - 0.26, dt * 120);

      let stepX = remX * factor;
      let stepY = remY * factor;
      if (Math.abs(remX) >= 0.25 && Math.abs(stepX) < 0.25) stepX = remX > 0 ? 0.25 : -0.25;
      if (Math.abs(remY) >= 0.25 && Math.abs(stepY) < 0.25) stepY = remY > 0 ? 0.25 : -0.25;

      smoothQueueX -= stepX;
      smoothQueueY -= stepY;

      applyWheelWithChaining(smoothTarget, stepX, stepY);
      smoothRafId = window.requestAnimationFrame(tick);
    };

    smoothRafId = window.requestAnimationFrame(tick);
  }

  /**
   * Checks whether `startNode` or any scrollable ancestor still has horizontal room to scroll in `dx`'s direction.
   * Returning `false` preserves Chrome/macOS 2-finger Back/Forward overscroll navigation swipes.
   */
  function hasHorizontalScrollRoom(startNode, dx) {
    if (Math.abs(dx) < 0.01) return false;
    let node = startNode && startNode.nodeType === Node.TEXT_NODE ? startNode.parentElement : startNode;
    const docEl = document.scrollingElement || document.documentElement || document.body;

    while (node && node !== document && node !== document.documentElement) {
      if (node instanceof Element) {
        const cap = getScrollCapabilities(node);
        if (cap.canX && canScrollDelta(node, dx, 0)) {
          return true;
        }
      }
      if (node.parentNode) {
        node = node.parentNode;
      } else if (node instanceof ShadowRoot && node.host) {
        node = node.host;
      } else {
        break;
      }
    }

    if (document.body) {
      const bodyCap = getScrollCapabilities(document.body);
      if (bodyCap.canX && canScrollDelta(document.body, dx, 0)) {
        return true;
      }
    }

    return Boolean(
      docEl &&
        docEl.scrollWidth > docEl.clientWidth + 4 &&
        isViewportAxisOverflowAllowed("x") &&
        canScrollDelta(docEl, dx, 0)
    );
  }

  /**
   * Coalesces multiple rapid wheel events within a single vsync interval into one `rAF` scroll flush
   * so continuous 120 Hz trackpad movement aligns cleanly with browser paint frames without decay lag.
   */
  function enqueueDirectWheel(targetNode, dx, dy) {
    directWheelTarget = targetNode;
    directWheelX += dx;
    directWheelY += dy;

    if (directWheelRafId !== null) return;
    directWheelRafId = window.requestAnimationFrame(() => {
      const fx = directWheelX;
      const fy = directWheelY;
      const target = directWheelTarget;
      directWheelX = 0;
      directWheelY = 0;
      directWheelRafId = null;
      if (fx !== 0 || fy !== 0) {
        applyWheelWithChaining(target, fx, fy);
      }
    });
  }

  /**
   * Intercepts trusted user `wheel` events to apply heuristic Trackpad vs. Mouse rules.
   */
  function onWheel(event) {
    if (!event.isTrusted || !settings.isEnabled || !settings.perDeviceScrollEnabled || isExcludedSite) {
      return;
    }
    // Preserve native browser pinch-to-zoom (`ctrlKey` synthetic wheel events).
    if (event.ctrlKey) {
      return;
    }

    const { source, gestureAxis } = wheelClassifier.classifySample({
      deltaX: event.deltaX,
      deltaY: event.deltaY,
      deltaMode: event.deltaMode,
      timestampMs: event.timeStamp,
      shiftKey: event.shiftKey,
    });
    const profile = settings.scrollProfiles[source];
    const tx = math.transformWheelDelta({
      deltaX: event.deltaX,
      deltaY: event.deltaY,
      deltaMode: event.deltaMode,
      lineHeightPx: 40,
      pageHeightPx: window.innerHeight || 800,
      profile,
      gestureAxis,
    });

    if (!tx.active) {
      return;
    }

    // For un-flipped horizontal profiles (e.g. speed/smoothing only), leave horizontal edge overscroll
    // unconsumed so 2-finger Back/Forward swipes keep working. When `flipHorizontal` IS enabled,
    // also intercept if the raw delta would otherwise scroll natives in the wrong (un-flipped) direction.
    if (gestureAxis === "horizontal") {
      const hasRoomFlipped = hasHorizontalScrollRoom(event.target, tx.dx);
      const hasRoomNative = profile.flipHorizontal && hasHorizontalScrollRoom(event.target, event.deltaX);
      if (!hasRoomFlipped && !hasRoomNative) {
        return;
      }
    }

    if (event.cancelable) {
      event.preventDefault();
    }

    if (profile.smoothScrolling) {
      enqueueSmoothWheel(event.target, tx.dx, tx.dy);
    } else {
      enqueueDirectWheel(event.target, tx.dx, tx.dy);
    }
  }

  /**
   * Dynamically attaches or detaches the non-passive `wheel` listener so Chrome uses native compositor
   * scrolling with zero JS overhead whenever no wheel rules are active on the current site.
   */
  function syncWheelListener() {
    const wantsWheelHook =
      settings.isEnabled &&
      settings.perDeviceScrollEnabled &&
      !isExcludedSite &&
      (math.profileHasOverrides(settings.scrollProfiles.trackpad) ||
        math.profileHasOverrides(settings.scrollProfiles.mouse));

    if (wantsWheelHook && !isWheelListenerAttached) {
      window.addEventListener("wheel", onWheel, { capture: true, passive: false });
      isWheelListenerAttached = true;
    } else if (!wantsWheelHook && isWheelListenerAttached) {
      window.removeEventListener("wheel", onWheel, { capture: true });
      isWheelListenerAttached = false;
      directWheelX = 0;
      directWheelY = 0;
      if (directWheelRafId !== null) {
        window.cancelAnimationFrame(directWheelRafId);
        directWheelRafId = null;
      }
      smoothQueueX = 0;
      smoothQueueY = 0;
      if (smoothRafId !== null) {
        window.cancelAnimationFrame(smoothRafId);
        smoothRafId = null;
      }
    }
  }

  /**
   * Applies fresh settings from storage and shuts down active overlays if disabled or excluded.
   */
  function applySettings(raw, fromSync = false) {
    if (!raw && !fromSync) {
      return;
    }
    settingsHydrated = true;
    settings = math.mergeSettings(raw);
    isExcludedSite = math.isHostnameExcluded(window.location.hostname, settings.excludedDomains);
    syncWheelListener();

    if (!settings.isEnabled || !settings.autoScrollEnabled || isExcludedSite) {
      deactivateAutoScroll();
    } else if (reticleSvg && reticleSvg.style.display === "block") {
      // Update reticle size/visibility live if tweaked in the popup while active.
      showReticle(anchorX, anchorY);
    }
  }

  // Fast local cache hydration (~1-2 ms) + authoritative sync hydration + live updates.
  chrome.storage.local.get(STORAGE_KEY, (localStored) => {
    if (!settingsHydrated && localStored && localStored[STORAGE_KEY]) {
      applySettings(localStored[STORAGE_KEY], false);
    }
  });
  chrome.storage.sync.get(STORAGE_KEY, (stored) => {
    applySettings(stored && stored[STORAGE_KEY], true);
  });

  chrome.storage.onChanged.addListener((changes, areaName) => {
    if ((areaName === "sync" || areaName === "local") && changes[STORAGE_KEY]) {
      applySettings(changes[STORAGE_KEY].newValue, areaName === "sync");
    }
  });

  // Listen for keyboard shortcut & popup toggle messages from the background worker.
  chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
    if (!message || typeof message.type !== "string") return false;

    if (message.type === "toggleAutoScroll") {
      const active = toggleStickyFromCommand();
      sendResponse({ isScrollingActive: active });
      return false;
    }

    if (message.type === "getAutoScrollState") {
      sendResponse({ isScrollingActive: mode !== "idle" });
      return false;
    }

    return false;
  });

  // Attach capture-phase listeners early at `document_start` so page scripts do not swallow events first.
  window.addEventListener("mousedown", onMouseDown, { capture: true, passive: false });
  window.addEventListener("mouseup", onMouseUp, { capture: true, passive: false });
  window.addEventListener("auxclick", onAuxOrClick, { capture: true, passive: false });
  window.addEventListener("contextmenu", onContextMenu, { capture: true, passive: false });
  window.addEventListener("mousemove", onMouseMove, { capture: true, passive: true });
  window.addEventListener("keydown", onKeyDown, { capture: true, passive: false });
  window.addEventListener("blur", deactivateAutoScroll, { passive: true });
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState !== "visible") deactivateAutoScroll();
  });
})();
