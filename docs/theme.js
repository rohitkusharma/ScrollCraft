// Shared theme controller for ScrollCraft GitHub Pages (Dark / Light / System Default).
(function initScrollCraftTheme() {
  "use strict";

  const STORAGE_KEY = "sc_theme";
  const VALID_MODES = new Set(["system", "light", "dark"]);
  const media = window.matchMedia("(prefers-color-scheme: light)");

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

    const buttons = document.querySelectorAll("[data-theme-option]");
    for (const btn of buttons) {
      const active = btn.getAttribute("data-theme-option") === chosen;
      btn.classList.toggle("active", active);
      btn.setAttribute("aria-pressed", active ? "true" : "false");
    }
  }

  // Apply synchronously before first paint to prevent a light/dark flash.
  applyMode(getSavedMode());

  media.addEventListener("change", () => {
    if (getSavedMode() === "system") {
      applyMode("system");
    }
  });

  window.addEventListener("DOMContentLoaded", () => {
    applyMode(getSavedMode());
    for (const btn of document.querySelectorAll("[data-theme-option]")) {
      btn.addEventListener("click", () => {
        const nextMode = btn.getAttribute("data-theme-option");
        try {
          window.localStorage.setItem(STORAGE_KEY, nextMode);
        } catch (_) {
          // Ignore storage restrictions.
        }
        applyMode(nextMode);
      });
    }
  });
})();
