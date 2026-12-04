// File: extension/src/math.js (Module: ScrollCraftExtensionMath)
// Pure JavaScript utilities shared across the content script, popup, background worker, and Node tests.
// Implements auto-scroll kinematics, heuristic Trackpad vs. Mouse wheel classification, wheel delta transforms,
// settings normalization, and hostname exclusion matching.

(function initScrollCraftMath(rootScope) {
  "use strict";

  /**
   * Default configuration stored in `chrome.storage.sync` and merged defensively on read.
   */
  const DEFAULT_SETTINGS = Object.freeze({
    schemaVersion: 2,
    isEnabled: true,
    perDeviceScrollEnabled: true,
    scrollProfiles: Object.freeze({
      trackpad: Object.freeze({
        flipVertical: false,
        flipHorizontal: false,
        speedMultiplier: 1.0,
        smoothScrolling: false,
      }),
      mouse: Object.freeze({
        flipVertical: false,
        flipHorizontal: false,
        speedMultiplier: 1.0,
        smoothScrolling: false,
      }),
    }),
    autoScrollEnabled: true,
    shortcutToggleEnabled: true,
    triggerMode: "both", // "both" | "toggleOnly" | "holdOnly"
    scrollAxes: "omnidirectional", // "omnidirectional" | "verticalOnly"
    deadzoneRadius: 14,
    speedMultiplier: 1.0,
    accelerationExponent: 1.65,
    reverseDirection: false,
    smartPassthrough: true,
    showReticle: true,
    reticleSize: 30,
    holdThresholdMs: 220,
    excludedDomains: Object.freeze([]),
  });

  /**
   * Clamps `value` to `[min, max]`, falling back to `fallback` when non-finite.
   */
  function clampNumber(value, min, max, fallback) {
    const n = Number(value);
    if (!Number.isFinite(n)) return fallback;
    return Math.min(Math.max(n, min), max);
  }

  /**
   * Normalizes one heuristic device scroll profile (`trackpad` or `mouse`).
   */
  function sanitizeProfile(rawProfile, defaultProfile) {
    const src = rawProfile && typeof rawProfile === "object" ? rawProfile : {};
    return {
      flipVertical: typeof src.flipVertical === "boolean" ? src.flipVertical : defaultProfile.flipVertical,
      flipHorizontal: typeof src.flipHorizontal === "boolean" ? src.flipHorizontal : defaultProfile.flipHorizontal,
      speedMultiplier: clampNumber(src.speedMultiplier, 0.25, 4.0, defaultProfile.speedMultiplier),
      smoothScrolling: typeof src.smoothScrolling === "boolean" ? src.smoothScrolling : defaultProfile.smoothScrolling,
    };
  }

  /**
   * Deep-merges partial stored user preferences with `DEFAULT_SETTINGS` and enforces safe ranges.
   */
  function mergeSettings(raw) {
    const src = raw && typeof raw === "object" ? raw : {};
    const profiles = src.scrollProfiles && typeof src.scrollProfiles === "object" ? src.scrollProfiles : {};
    const validTriggers = new Set(["both", "toggleOnly", "holdOnly"]);
    const validAxes = new Set(["omnidirectional", "verticalOnly"]);

    // One-time v1 -> v2 migration: early v1 installs defaulted `mouse.smoothScrolling` to `true`,
    // which routed discrete mouse wheel events through main-thread rAF smoothing.
    const isLegacyV1 = raw && typeof raw === "object" && Number(src.schemaVersion || 1) < 2;
    const rawMouseProfile =
      isLegacyV1 && profiles.mouse && typeof profiles.mouse === "object"
        ? { ...profiles.mouse, smoothScrolling: false }
        : profiles.mouse;

    // Deduplicate and normalize stored domain exclusions.
    const rawDomains = Array.isArray(src.excludedDomains) ? src.excludedDomains : DEFAULT_SETTINGS.excludedDomains;
    const normalizedDomains = [];
    const seen = new Set();
    for (const item of rawDomains) {
      const domain = normalizeDomain(item);
      if (domain && !seen.has(domain)) {
        seen.add(domain);
        normalizedDomains.push(domain);
      }
    }

    return {
      schemaVersion: Math.max(2, Number(src.schemaVersion) || 2),
      isEnabled: typeof src.isEnabled === "boolean" ? src.isEnabled : DEFAULT_SETTINGS.isEnabled,
      perDeviceScrollEnabled:
        typeof src.perDeviceScrollEnabled === "boolean"
          ? src.perDeviceScrollEnabled
          : DEFAULT_SETTINGS.perDeviceScrollEnabled,
      scrollProfiles: {
        trackpad: sanitizeProfile(profiles.trackpad, DEFAULT_SETTINGS.scrollProfiles.trackpad),
        mouse: sanitizeProfile(rawMouseProfile, DEFAULT_SETTINGS.scrollProfiles.mouse),
      },
      autoScrollEnabled:
        typeof src.autoScrollEnabled === "boolean" ? src.autoScrollEnabled : DEFAULT_SETTINGS.autoScrollEnabled,
      shortcutToggleEnabled:
        typeof src.shortcutToggleEnabled === "boolean"
          ? src.shortcutToggleEnabled
          : DEFAULT_SETTINGS.shortcutToggleEnabled,
      triggerMode: validTriggers.has(src.triggerMode) ? src.triggerMode : DEFAULT_SETTINGS.triggerMode,
      scrollAxes: validAxes.has(src.scrollAxes) ? src.scrollAxes : DEFAULT_SETTINGS.scrollAxes,
      deadzoneRadius: clampNumber(src.deadzoneRadius, 4, 40, DEFAULT_SETTINGS.deadzoneRadius),
      speedMultiplier: clampNumber(src.speedMultiplier, 0.2, 3.0, DEFAULT_SETTINGS.speedMultiplier),
      accelerationExponent: clampNumber(src.accelerationExponent, 1.1, 2.2, DEFAULT_SETTINGS.accelerationExponent),
      reverseDirection:
        typeof src.reverseDirection === "boolean" ? src.reverseDirection : DEFAULT_SETTINGS.reverseDirection,
      smartPassthrough:
        typeof src.smartPassthrough === "boolean" ? src.smartPassthrough : DEFAULT_SETTINGS.smartPassthrough,
      showReticle: typeof src.showReticle === "boolean" ? src.showReticle : DEFAULT_SETTINGS.showReticle,
      reticleSize: clampNumber(src.reticleSize, 20, 60, DEFAULT_SETTINGS.reticleSize),
      holdThresholdMs: clampNumber(src.holdThresholdMs, 80, 600, DEFAULT_SETTINGS.holdThresholdMs),
      excludedDomains: normalizedDomains,
    };
  }

  /**
   * Classifies 2D scroll velocity signs (`vx`, `vy`) into one of the 9 reticle direction states.
   */
  function classifyDirection(vx, vy) {
    const eps = 0.001;
    const horiz = vx > eps ? 1 : vx < -eps ? -1 : 0;
    const vert = vy > eps ? 1 : vy < -eps ? -1 : 0;

    if (horiz === 0 && vert === -1) return "up";
    if (horiz === 0 && vert === 1) return "down";
    if (horiz === -1 && vert === 0) return "left";
    if (horiz === 1 && vert === 0) return "right";
    if (horiz === -1 && vert === -1) return "upLeft";
    if (horiz === 1 && vert === -1) return "upRight";
    if (horiz === -1 && vert === 1) return "downLeft";
    if (horiz === 1 && vert === 1) return "downRight";
    return "idle";
  }

  /**
   * Computes continuous auto-scroll velocity in CSS pixels/second from pointer displacement
   * relative to the reticle anchor, matching ScrollCraft's macOS progressive acceleration curve.
   */
  function computeVelocity({
    dx,
    dy,
    deadzone,
    speedMultiplier,
    exponent,
    verticalOnly,
    maxSpeed = 12000,
  }) {
    const clampedDeadzone = Math.max(2, deadzone);
    const effectiveDX = verticalOnly ? 0 : dx;
    const radialDistance = Math.hypot(effectiveDX, dy);

    // Stay completely idle inside the deadzone radius.
    if (radialDistance <= clampedDeadzone) {
      return { vx: 0, vy: 0, direction: "idle" };
    }

    // Apply a soft per-axis threshold so mostly vertical drags do not drift horizontally.
    const axisThreshold = Math.max(clampedDeadzone * 0.65, 8);
    const filteredDX = !verticalOnly && Math.abs(dx) > axisThreshold ? dx : 0;
    const filteredDY = Math.abs(dy) > axisThreshold ? dy : 0;
    const filteredDist = Math.hypot(filteredDX, filteredDY);

    if (filteredDist <= 0) {
      return { vx: 0, vy: 0, direction: "idle" };
    }

    // Combine linear ramp for fine control with an exponential curve for rapid page jumps.
    const effectiveDistance = Math.max(0, radialDistance - clampedDeadzone);
    const rawSpeed =
      speedMultiplier * (effectiveDistance * 2.2 + Math.pow(effectiveDistance, exponent) * 0.45);
    const speed = Math.min(Math.max(0, rawSpeed), maxSpeed);

    const vx = speed * (filteredDX / filteredDist);
    const vy = speed * (filteredDY / filteredDist);
    return {
      vx,
      vy,
      direction: classifyDirection(vx, vy),
    };
  }

  /**
   * Creates a stateful heuristic classifier distinguishing Trackpad (continuous precision gestures)
   * from Mouse (notched wheel detents) using delta units, fractional values, dual-axis input, and cadence.
   */
  function createWheelClassifier() {
    let lastTimestampMs = -Infinity;
    let lastTrackpadAtMs = -Infinity;
    let lastClassification = "mouse";
    let fastSmallStreak = 0;

    // Per-gesture dominant axis tracking so horizontal 2-finger drags never suffer
    // early or mid-swipe vertical-wobble `preventDefault()` calls (which abort Back/Forward swipe).
    let gestureAxis = "unknown"; // "unknown" | "horizontal" | "vertical"
    let gestureAccumX = 0;
    let gestureAccumY = 0;

    /**
     * Classifies one wheel event sample, returning both device `"trackpad" | "mouse"` and locked `gestureAxis`.
     */
    function classifySample({ deltaX = 0, deltaY = 0, deltaMode = 0, timestampMs = 0, shiftKey = false }) {
      const absX = Math.abs(deltaX);
      const absY = Math.abs(deltaY);
      const maxAbs = Math.max(absX, absY);
      const dt = timestampMs - lastTimestampMs;
      lastTimestampMs = timestampMs;

      // Start a fresh gesture after > 320 ms pause or discrete mouse mode switches.
      if (!(dt >= 0 && dt <= 320) || deltaMode !== 0) {
        gestureAxis = "unknown";
        gestureAccumX = 0;
        gestureAccumY = 0;
      }

      if (deltaMode === 0 && !shiftKey) {
        gestureAccumX += absX;
        gestureAccumY += absY;

        if (gestureAxis === "unknown") {
          if ((absX >= 1 && absY === 0) || (absX >= 3 && absX > absY * 1.35)) {
            gestureAxis = "horizontal";
          } else if (absY >= 3 && absY > absX * 1.6) {
            gestureAxis = "vertical";
          } else if (gestureAccumX + gestureAccumY >= 8) {
            gestureAxis = gestureAccumX >= gestureAccumY ? "horizontal" : "vertical";
          }
        } else if (
          gestureAxis === "vertical" &&
          ((absX >= 4 && absY === 0) || (absX >= 8 && absX > absY * 2.5) || (gestureAccumY < 24 && absX >= 5 && gestureAccumX > gestureAccumY * 1.5))
        ) {
          // Switch cleanly to horizontal if user transitions straight into horizontal trackpad scrolling.
          gestureAxis = "horizontal";
          gestureAccumX = absX;
          gestureAccumY = 0;
        } else if (
          gestureAxis === "horizontal" &&
          ((absY >= 4 && absX === 0) || (absY >= 8 && absY > absX * 2.5))
        ) {
          gestureAxis = "vertical";
          gestureAccumY = absY;
          gestureAccumX = 0;
        }
      } else {
        gestureAxis = absX > absY ? "horizontal" : "vertical";
      }

      // Line/page wheel modes and Shift+Wheel always originate from mouse wheels.
      if (deltaMode !== 0 || shiftKey) {
        fastSmallStreak = 0;
        lastTrackpadAtMs = -Infinity;
        lastClassification = "mouse";
        return { source: "mouse", gestureAxis };
      }

      const timeSinceTrackpad = timestampMs - lastTrackpadAtMs;
      const inActiveTrackpadGesture = lastClassification === "trackpad" && timeSinceTrackpad <= 320;

      // Windows/Linux Chrome emits 100/120/53 px multiples for discrete notched mouse wheel steps.
      // Only break an active trackpad gesture if there was a genuine inter-device pause (> 150 ms),
      // so main-thread jank / coalesced high-speed trackpad deltas never flip mid-drag to mouse.
      const looksLikeNotchMultiple =
        maxAbs >= 80 && (maxAbs % 100 === 0 || maxAbs % 120 === 0 || maxAbs % 53 === 0);
      if (looksLikeNotchMultiple && (!inActiveTrackpadGesture || dt > 150)) {
        fastSmallStreak = 0;
        lastTrackpadAtMs = -Infinity;
        lastClassification = "mouse";
        return { source: "mouse", gestureAxis };
      }

      // Simultaneous X + Y or un-shifted horizontal trackpad motion classifies as trackpad immediately
      // on frame 0 so reversed 2-finger browser swipes intercept before Chromium's native HistorySwiper latches.
      const hasDualAxis = absX > 0 && absY > 0;
      const isHorizontalTrackpad = absX > 0 && absY === 0;
      if (hasDualAxis || isHorizontalTrackpad) {
        fastSmallStreak = 3;
        lastTrackpadAtMs = timestampMs;
        lastClassification = "trackpad";
        return { source: "trackpad", gestureAxis };
      }

      // Single-axis continuous trackpad stream:
      // - 120 Hz ProMotion/trackpad cadence (dt <= 13 ms, small delta < 35 px) locks immediately on frame 2, OR
      // - 50-60 Hz cadence (dt <= 22 ms, small delta < 45 px) locks after 2 fast intervals (3 frames).
      if (maxAbs > 0 && maxAbs < 45 && dt >= 0 && dt <= 22) {
        fastSmallStreak += dt <= 13 && maxAbs < 35 ? 2 : 1;
      } else if (!inActiveTrackpadGesture) {
        fastSmallStreak = 0;
      }

      if (fastSmallStreak >= 2) {
        lastTrackpadAtMs = timestampMs;
        lastClassification = "trackpad";
        return { source: "trackpad", gestureAxis };
      }

      // Preserve active trackpad classification across continuous dragging pauses & 1-2s deceleration tails;
      // require a real pause (> 150 ms) with a coarse jump (>= 45 px) or > 320 ms idle to switch to mouse.
      const momentumWindowMs = maxAbs <= 24 ? 320 : 220;
      const looksCoarseMouseSwitch = maxAbs >= 45 && dt > 150;
      if (!looksCoarseMouseSwitch && lastClassification === "trackpad" && timeSinceTrackpad <= momentumWindowMs) {
        lastTrackpadAtMs = timestampMs;
        return { source: "trackpad", gestureAxis };
      }

      lastClassification = "mouse";
      return { source: "mouse", gestureAxis };
    }

    /**
     * Convenience wrapper returning `"trackpad"` or `"mouse"`.
     */
    function classify(sample) {
      return classifySample(sample).source;
    }

    /**
     * Resets classifier timing and gesture axis state.
     */
    function reset() {
      lastTimestampMs = -Infinity;
      lastTrackpadAtMs = -Infinity;
      lastClassification = "mouse";
      fastSmallStreak = 0;
      gestureAxis = "unknown";
      gestureAccumX = 0;
      gestureAccumY = 0;
    }

    return { classify, classifySample, reset };
  }

  /**
   * Returns `true` if a device profile modifies scroll direction, speed, or smoothing.
   */
  function profileHasOverrides(profile) {
    if (!profile) return false;
    const speed = clampNumber(profile.speedMultiplier, 0.25, 4.0, 1.0);
    return Boolean(
      profile.flipVertical ||
        profile.flipHorizontal ||
        profile.smoothScrolling ||
        Math.abs(speed - 1.0) >= 0.001
    );
  }

  /**
   * Computes transformed wheel pixel deltas (`dx`, `dy`) for a device profile, reporting `active = false`
   * when the gesture's dominant axis has no override (preserving native 2-finger swipes and compositor scrolling).
   */
  function transformWheelDelta({
    deltaX = 0,
    deltaY = 0,
    deltaMode = 0,
    lineHeightPx = 40,
    pageHeightPx = 800,
    profile,
    gestureAxis,
  }) {
    const p = profile || DEFAULT_SETTINGS.scrollProfiles.mouse;
    const needsFlipY = Boolean(p.flipVertical);
    const needsFlipX = Boolean(p.flipHorizontal);
    const speed = clampNumber(p.speedMultiplier, 0.25, 4.0, 1.0);
    const needsSpeed = Math.abs(speed - 1.0) >= 0.001;
    const needsSmooth = Boolean(p.smoothScrolling);

    const hasActiveYOverride = needsFlipY || needsSpeed || needsSmooth;
    const hasActiveXOverride = needsFlipX || needsSpeed || needsSmooth;

    if (!hasActiveYOverride && !hasActiveXOverride) {
      return { dx: deltaX, dy: deltaY, active: false };
    }

    // Leave tiny initial touchdown samples untouched until gesture direction settles so Chromium's
    // 2-finger Back/Forward HistorySwiper does not abort on an ambiguous frame 0.
    if (gestureAxis === "unknown") {
      return { dx: deltaX, dy: deltaY, active: false };
    }

    const absX = Math.abs(deltaX);
    const absY = Math.abs(deltaY);

    if (gestureAxis === "horizontal" && !hasActiveXOverride) {
      return { dx: deltaX, dy: deltaY, active: false };
    }
    if (gestureAxis === "vertical" && !hasActiveYOverride) {
      return { dx: deltaX, dy: deltaY, active: false };
    }

    // Fallback directional guard when called statelessly without `gestureAxis`.
    if (absX > 0 && !hasActiveXOverride && (absY === 0 || absX > absY * 1.2)) {
      return { dx: deltaX, dy: deltaY, active: false };
    }
    if (absY > 0 && !hasActiveYOverride && (absX === 0 || absY > absX * 1.2)) {
      return { dx: deltaX, dy: deltaY, active: false };
    }

    // Normalize line/page wheel units to CSS pixels before scaling and flipping.
    const unitScale = deltaMode === 1 ? lineHeightPx : deltaMode === 2 ? pageHeightPx : 1;
    const dx = deltaX * unitScale * (needsFlipX ? -1 : 1) * speed;
    const dy = deltaY * unitScale * (needsFlipY ? -1 : 1) * speed;
    return { dx, dy, active: true };
  }

  /**
   * Extracts a clean lowercase hostname (preserving optional `*.` wildcard prefix) from URLs or domain inputs.
   */
  function normalizeDomain(input) {
    if (typeof input !== "string") return "";
    let raw = input.trim().toLowerCase();
    if (!raw) return "";

    const hasWildcard = raw.startsWith("*.");
    if (hasWildcard) {
      raw = raw.slice(2);
    }

    // Strip URL scheme, path, query, fragment, and port if the user pasted a full URL.
    raw = raw.replace(/^[a-z][a-z0-9+.-]*:\/\//i, "");
    raw = raw.split("/")[0].split("?")[0].split("#")[0];
    raw = raw.split(":")[0].replace(/^\.+|\.+$/g, "");

    if (!raw || /\s/.test(raw)) return "";
    return hasWildcard ? `*.${raw}` : raw;
  }

  /**
   * Returns `true` when `hostname` matches any rule in `excludedDomains` (exact or subdomain match).
   */
  function isHostnameExcluded(hostname, excludedDomains) {
    const host = normalizeDomain(hostname);
    if (!host || !Array.isArray(excludedDomains) || excludedDomains.length === 0) {
      return false;
    }

    for (const rawRule of excludedDomains) {
      const rule = normalizeDomain(rawRule);
      if (!rule) continue;

      const base = rule.startsWith("*.") ? rule.slice(2) : rule;
      if (host === base || host.endsWith(`.${base}`)) {
        return true;
      }
    }
    return false;
  }

  const api = {
    DEFAULT_SETTINGS,
    clampNumber,
    mergeSettings,
    classifyDirection,
    computeVelocity,
    createWheelClassifier,
    profileHasOverrides,
    transformWheelDelta,
    normalizeDomain,
    isHostnameExcluded,
  };

  // Export for both browser globals (content script / popup / service worker) and Node test runner.
  rootScope.ScrollCraftMath = api;
  if (typeof module !== "undefined" && module.exports) {
    module.exports = api;
  }
})(typeof globalThis !== "undefined" ? globalThis : self);
