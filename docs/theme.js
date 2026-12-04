// Shared Google-style theme dropdown controller for ScrollCraft GitHub Pages (System / Light / Dark).
(function initScrollCraftTheme() {
  "use strict";

  const STORAGE_KEY = "sc_theme";
  const VALID_MODES = new Set(["system", "light", "dark"]);
  const media = window.matchMedia("(prefers-color-scheme: light)");

  const ICONS = {
    system:
      '<svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="2" y="3" width="20" height="14" rx="2"/><line x1="8" y1="21" x2="16" y2="21"/><line x1="12" y1="17" x2="12" y2="21"/></svg>',
    light:
      '<svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="4"/><path d="M12 2v2"/><path d="M12 20v2"/><path d="m4.93 4.93 1.41 1.41"/><path d="m17.66 17.66 1.41 1.41"/><path d="M2 12h2"/><path d="M20 12h2"/><path d="m6.34 17.66-1.41 1.41"/><path d="m19.07 4.93-1.41 1.41"/></svg>',
    dark:
      '<svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 3a6 6 0 0 0 9 9 9 9 0 1 1-9-9Z"/></svg>',
    caret:
      '<svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m6 9 6 6 6-6"/></svg>',
    check:
      '<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="20 6 9 17 4 12"/></svg>',
  };

  const OPTIONS = [
    { id: "system", label: "System default" },
    { id: "light", label: "Light" },
    { id: "dark", label: "Dark" },
  ];

  function getSavedMode() {
    try {
      const saved = window.localStorage.getItem(STORAGE_KEY);
      return VALID_MODES.has(saved) ? saved : "system";
    } catch (_) {
      return "system";
    }
  }

  function applyMode(mode) {
    const chosen = VALID_MODES.has(mode) ? mode : "system";
    const resolved = chosen === "system" ? (media.matches ? "light" : "dark") : chosen;
    document.documentElement.setAttribute("data-theme", resolved);
    document.documentElement.setAttribute("data-theme-mode", chosen);

    const triggerIcon = document.querySelector("[data-theme-trigger-icon]");
    if (triggerIcon) {
      triggerIcon.innerHTML = ICONS[chosen] || ICONS.system;
    }

    const trigger = document.querySelector("[data-theme-trigger]");
    if (trigger) {
      const currentOpt = OPTIONS.find((o) => o.id === chosen);
      trigger.title = `Theme: ${currentOpt ? currentOpt.label : "System default"}`;
    }

    for (const item of document.querySelectorAll("[data-theme-option]")) {
      const active = item.getAttribute("data-theme-option") === chosen;
      item.classList.toggle("active", active);
      item.setAttribute("aria-checked", active ? "true" : "false");
    }
  }

  function mountDropdown() {
    const host = document.querySelector("[data-theme-dropdown]");
    if (!host) return;

    host.innerHTML = `
      <button type="button" class="theme-trigger" data-theme-trigger aria-haspopup="menu" aria-expanded="false" aria-label="Appearance theme">
        <span class="theme-trigger-icon" data-theme-trigger-icon>${ICONS.system}</span>
        <span class="theme-trigger-caret">${ICONS.caret}</span>
      </button>
      <div class="theme-menu" data-theme-menu role="menu" aria-label="Color theme">
        ${OPTIONS.map(
          (opt) => `
          <button type="button" class="theme-option" role="menuitemradio" aria-checked="false" data-theme-option="${opt.id}">
            <span class="theme-option-icon">${ICONS[opt.id]}</span>
            <span class="theme-option-label">${opt.label}</span>
            <span class="theme-option-check">${ICONS.check}</span>
          </button>`
        ).join("")}
      </div>
    `;

    const trigger = host.querySelector("[data-theme-trigger]");
    const menu = host.querySelector("[data-theme-menu]");

    function setOpen(open) {
      host.classList.toggle("open", open);
      trigger.setAttribute("aria-expanded", open ? "true" : "false");
    }

    trigger.addEventListener("click", (e) => {
      e.stopPropagation();
      setOpen(!host.classList.contains("open"));
    });

    for (const btn of menu.querySelectorAll("[data-theme-option]")) {
      btn.addEventListener("click", (e) => {
        e.stopPropagation();
        const nextMode = btn.getAttribute("data-theme-option");
        try {
          window.localStorage.setItem(STORAGE_KEY, nextMode);
        } catch (_) {
          // Ignore storage restrictions.
        }
        applyMode(nextMode);
        setOpen(false);
      });
    }

    document.addEventListener("click", (e) => {
      if (!host.contains(e.target)) {
        setOpen(false);
      }
    });

    document.addEventListener("keydown", (e) => {
      if (e.key === "Escape") {
        setOpen(false);
      }
    });
  }

  // Apply theme synchronously before first paint to prevent a light/dark flash.
  applyMode(getSavedMode());

  media.addEventListener("change", () => {
    if (getSavedMode() === "system") {
      applyMode("system");
    }
  });

  window.addEventListener("DOMContentLoaded", () => {
    mountDropdown();
    applyMode(getSavedMode());
  });
})();
