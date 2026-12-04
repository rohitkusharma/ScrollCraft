// File: extension/src/popup.js (Module: ScrollCraftPopup)
// Drives the extension popup UI, reads/writes settings via `chrome.storage.sync`, triggers live
// auto-scroll toggles on the current tab, updates keyboard shortcut hints, and manages excluded domains.

(function initScrollCraftPopup() {
  "use strict";

  const math = globalThis.ScrollCraftMath;
  const STORAGE_KEY = "settings";

  let settings = math.mergeSettings(null);
  let activeTab = null;
  let activeHost = "";
  let selectedDevice = "trackpad";
  let isExclusionsOpen = false;
  let isTabAutoScrolling = false;

  const els = {
    isEnabled: document.getElementById("isEnabled"),
    statusSubtitle: document.getElementById("statusSubtitle"),
    tabButtons: Array.from(document.querySelectorAll("[data-tab]")),
    tabDevices: document.getElementById("tab-devices"),
    tabAutoScroll: document.getElementById("tab-autoScroll"),
    perDeviceScrollEnabled: document.getElementById("perDeviceScrollEnabled"),
    deviceRulesCard: document.getElementById("deviceRulesCard"),
    deviceButtons: Array.from(document.querySelectorAll("[data-device]")),
    deviceCardTitle: document.getElementById("deviceCardTitle"),
    deviceCardSub: document.getElementById("deviceCardSub"),
    resetDeviceBtn: document.getElementById("resetDeviceBtn"),
    devFlipVertical: document.getElementById("devFlipVertical"),
    devFlipHorizontal: document.getElementById("devFlipHorizontal"),
    devSmoothScrolling: document.getElementById("devSmoothScrolling"),
    devSpeed: document.getElementById("devSpeed"),
    devSpeedVal: document.getElementById("devSpeedVal"),
    autoScrollEnabled: document.getElementById("autoScrollEnabled"),
    toggleAutoScrollNowBtn: document.getElementById("toggleAutoScrollNowBtn"),
    autoScrollCard: document.getElementById("autoScrollCard"),
    triggerMode: document.getElementById("triggerMode"),
    axesButtons: Array.from(document.querySelectorAll("[data-axes]")),
    autoSpeed: document.getElementById("autoSpeed"),
    autoSpeedVal: document.getElementById("autoSpeedVal"),
    deadzoneRadius: document.getElementById("deadzoneRadius"),
    deadzoneVal: document.getElementById("deadzoneVal"),
    accelerationExponent: document.getElementById("accelerationExponent"),
    accelVal: document.getElementById("accelVal"),
    reticleSize: document.getElementById("reticleSize"),
    reticleVal: document.getElementById("reticleVal"),
    shortcutToggleEnabled: document.getElementById("shortcutToggleEnabled"),
    shortcutKeyHint: document.getElementById("shortcutKeyHint"),
    openShortcutsBtn: document.getElementById("openShortcutsBtn"),
    smartPassthrough: document.getElementById("smartPassthrough"),
    showReticle: document.getElementById("showReticle"),
    reverseDirection: document.getElementById("reverseDirection"),
    exclusionsToggleBtn: document.getElementById("exclusionsToggleBtn"),
    exclusionsTitle: document.getElementById("exclusionsTitle"),
    exclusionsChevron: document.getElementById("exclusionsChevron"),
    exclusionsBody: document.getElementById("exclusionsBody"),
    excludeCurrentSiteBtn: document.getElementById("excludeCurrentSiteBtn"),
    newDomainInput: document.getElementById("newDomainInput"),
    addDomainBtn: document.getElementById("addDomainBtn"),
    excludedDomainsList: document.getElementById("excludedDomainsList"),
    resetDefaultsBtn: document.getElementById("resetDefaultsBtn"),
  };

  /**
   * Parses hostname for web/file URLs; returns empty string on restricted browser tabs.
   */
  function parseHostname(rawUrl) {
    if (!rawUrl) return "";
    try {
      const url = new URL(rawUrl);
      if (url.protocol !== "http:" && url.protocol !== "https:" && url.protocol !== "file:") {
        return "";
      }
      return url.hostname || "";
    } catch (_) {
      return "";
    }
  }

  /**
   * Persists normalized `settings` back to `chrome.storage.sync`.
   */
  function saveSettings() {
    settings = math.mergeSettings(settings);
    chrome.storage.sync.set({ [STORAGE_KEY]: settings });
    chrome.storage.local.set({ [STORAGE_KEY]: settings });
  }

  /**
   * Refreshes the entire popup DOM from current `settings` and `activeTab` state.
   */
  function render() {
    const excluded = activeHost ? math.isHostnameExcluded(activeHost, settings.excludedDomains) : false;

    els.isEnabled.checked = settings.isEnabled;
    if (!settings.isEnabled) {
      els.statusSubtitle.textContent = "Paused";
    } else if (!activeHost) {
      els.statusSubtitle.textContent = "Browser page (restricted)";
    } else if (excluded) {
      els.statusSubtitle.textContent = `Excluded on ${activeHost}`;
    } else {
      els.statusSubtitle.textContent = `Active on ${activeHost}`;
    }

    // Tab 1: Scroll Rules
    els.perDeviceScrollEnabled.checked = settings.perDeviceScrollEnabled;
    els.deviceRulesCard.classList.toggle("disabled", !settings.perDeviceScrollEnabled);

    for (const btn of els.deviceButtons) {
      btn.classList.toggle("active", btn.dataset.device === selectedDevice);
    }

    const profile = settings.scrollProfiles[selectedDevice];
    if (selectedDevice === "trackpad") {
      els.deviceCardTitle.textContent = "Trackpad (Continuous)";
      els.deviceCardSub.textContent = "Matches precision touch & continuous wheel gestures";
    } else {
      els.deviceCardTitle.textContent = "Mouse (Notched Wheel)";
      els.deviceCardSub.textContent = "Matches discrete wheel notches & line-step scrolls";
    }
    els.devFlipVertical.checked = profile.flipVertical;
    els.devFlipHorizontal.checked = profile.flipHorizontal;
    els.devSmoothScrolling.checked = profile.smoothScrolling;
    els.devSpeed.value = String(profile.speedMultiplier);
    els.devSpeedVal.textContent = `${profile.speedMultiplier.toFixed(2)}x`;

    // Tab 2: Auto-Scroll
    els.autoScrollEnabled.checked = settings.autoScrollEnabled;
    els.autoScrollCard.classList.toggle("disabled", !settings.autoScrollEnabled);
    const canToggleNow = Boolean(activeTab && activeHost && settings.isEnabled && settings.autoScrollEnabled && !excluded);
    els.toggleAutoScrollNowBtn.disabled = !canToggleNow;
    els.toggleAutoScrollNowBtn.classList.toggle("active", isTabAutoScrolling);
    els.toggleAutoScrollNowBtn.textContent = isTabAutoScrolling ? "Stop Auto-Scroll" : "Toggle Now";

    els.triggerMode.value = settings.triggerMode;
    for (const btn of els.axesButtons) {
      btn.classList.toggle("active", btn.dataset.axes === settings.scrollAxes);
    }

    els.autoSpeed.value = String(settings.speedMultiplier);
    els.autoSpeedVal.textContent = `${settings.speedMultiplier.toFixed(1)}x`;
    els.deadzoneRadius.value = String(settings.deadzoneRadius);
    els.deadzoneVal.textContent = `${Math.round(settings.deadzoneRadius)} px`;
    els.accelerationExponent.value = String(settings.accelerationExponent);
    els.accelVal.textContent = settings.accelerationExponent.toFixed(2);
    els.reticleSize.value = String(settings.reticleSize);
    els.reticleVal.textContent = `${Math.round(settings.reticleSize)} px`;

    els.shortcutToggleEnabled.checked = settings.shortcutToggleEnabled;
    els.smartPassthrough.checked = settings.smartPassthrough;
    els.showReticle.checked = settings.showReticle;
    els.reverseDirection.checked = settings.reverseDirection;

    // Excluded Sites collapsible list
    els.exclusionsTitle.textContent = `Excluded Sites (${settings.excludedDomains.length})`;
    els.exclusionsChevron.innerHTML = isExclusionsOpen ? "&#9652;" : "&#9662;";
    els.exclusionsBody.classList.toggle("hidden", !isExclusionsOpen);

    if (activeHost) {
      els.excludeCurrentSiteBtn.classList.remove("hidden");
      els.excludeCurrentSiteBtn.textContent = excluded
        ? `Remove ${activeHost} from Exclusions`
        : `Exclude ${activeHost}`;
    } else {
      els.excludeCurrentSiteBtn.classList.add("hidden");
    }

    els.excludedDomainsList.innerHTML = "";
    for (const domain of settings.excludedDomains) {
      const row = document.createElement("div");
      row.className = "domain-item";
      const label = document.createElement("span");
      label.textContent = domain;
      const removeBtn = document.createElement("button");
      removeBtn.type = "button";
      removeBtn.className = "remove-btn";
      removeBtn.textContent = "×";
      removeBtn.title = `Remove ${domain}`;
      removeBtn.addEventListener("click", () => {
        settings.excludedDomains = settings.excludedDomains.filter((d) => d !== domain);
        saveSettings();
        render();
      });
      row.append(label, removeBtn);
      els.excludedDomainsList.appendChild(row);
    }
  }

  // --- Wire UI interactions ---
  els.isEnabled.addEventListener("change", () => {
    settings.isEnabled = els.isEnabled.checked;
    saveSettings();
    render();
  });

  for (const btn of els.tabButtons) {
    btn.addEventListener("click", () => {
      const targetTab = btn.dataset.tab;
      for (const other of els.tabButtons) {
        const active = other.dataset.tab === targetTab;
        other.classList.toggle("active", active);
        other.setAttribute("aria-selected", active ? "true" : "false");
      }
      els.tabDevices.classList.toggle("active", targetTab === "devices");
      els.tabAutoScroll.classList.toggle("active", targetTab === "autoScroll");
    });
  }

  els.perDeviceScrollEnabled.addEventListener("change", () => {
    settings.perDeviceScrollEnabled = els.perDeviceScrollEnabled.checked;
    saveSettings();
    render();
  });

  for (const btn of els.deviceButtons) {
    btn.addEventListener("click", () => {
      selectedDevice = btn.dataset.device;
      render();
    });
  }

  els.resetDeviceBtn.addEventListener("click", () => {
    settings.scrollProfiles[selectedDevice] = {
      ...math.DEFAULT_SETTINGS.scrollProfiles[selectedDevice],
    };
    saveSettings();
    render();
  });

  els.devFlipVertical.addEventListener("change", () => {
    settings.scrollProfiles[selectedDevice].flipVertical = els.devFlipVertical.checked;
    saveSettings();
  });

  els.devFlipHorizontal.addEventListener("change", () => {
    settings.scrollProfiles[selectedDevice].flipHorizontal = els.devFlipHorizontal.checked;
    saveSettings();
  });

  els.devSmoothScrolling.addEventListener("change", () => {
    settings.scrollProfiles[selectedDevice].smoothScrolling = els.devSmoothScrolling.checked;
    saveSettings();
  });

  els.devSpeed.addEventListener("input", () => {
    const val = Number(els.devSpeed.value);
    settings.scrollProfiles[selectedDevice].speedMultiplier = val;
    els.devSpeedVal.textContent = `${val.toFixed(2)}x`;
    saveSettings();
  });

  els.autoScrollEnabled.addEventListener("change", () => {
    settings.autoScrollEnabled = els.autoScrollEnabled.checked;
    saveSettings();
    render();
  });

  els.toggleAutoScrollNowBtn.addEventListener("click", () => {
    if (!activeTab || typeof activeTab.id !== "number") return;
    chrome.runtime.sendMessage(
      { type: "toggleAutoScrollFromPopup", tabId: activeTab.id },
      (response) => {
        if (response && response.ok) {
          isTabAutoScrolling = Boolean(response.isScrollingActive);
          render();
          // Close the popup automatically when starting auto-scroll so the user can move freely.
          if (isTabAutoScrolling) {
            window.close();
          }
        }
      }
    );
  });

  els.triggerMode.addEventListener("change", () => {
    settings.triggerMode = els.triggerMode.value;
    saveSettings();
  });

  for (const btn of els.axesButtons) {
    btn.addEventListener("click", () => {
      settings.scrollAxes = btn.dataset.axes;
      saveSettings();
      render();
    });
  }

  els.autoSpeed.addEventListener("input", () => {
    settings.speedMultiplier = Number(els.autoSpeed.value);
    els.autoSpeedVal.textContent = `${settings.speedMultiplier.toFixed(1)}x`;
    saveSettings();
  });

  els.deadzoneRadius.addEventListener("input", () => {
    settings.deadzoneRadius = Number(els.deadzoneRadius.value);
    els.deadzoneVal.textContent = `${Math.round(settings.deadzoneRadius)} px`;
    saveSettings();
  });

  els.accelerationExponent.addEventListener("input", () => {
    settings.accelerationExponent = Number(els.accelerationExponent.value);
    els.accelVal.textContent = settings.accelerationExponent.toFixed(2);
    saveSettings();
  });

  els.reticleSize.addEventListener("input", () => {
    settings.reticleSize = Number(els.reticleSize.value);
    els.reticleVal.textContent = `${Math.round(settings.reticleSize)} px`;
    saveSettings();
  });

  els.shortcutToggleEnabled.addEventListener("change", () => {
    settings.shortcutToggleEnabled = els.shortcutToggleEnabled.checked;
    saveSettings();
  });

  els.openShortcutsBtn.addEventListener("click", () => {
    chrome.tabs.create({ url: "chrome://extensions/shortcuts" });
  });

  els.smartPassthrough.addEventListener("change", () => {
    settings.smartPassthrough = els.smartPassthrough.checked;
    saveSettings();
  });

  els.showReticle.addEventListener("change", () => {
    settings.showReticle = els.showReticle.checked;
    saveSettings();
  });

  els.reverseDirection.addEventListener("change", () => {
    settings.reverseDirection = els.reverseDirection.checked;
    saveSettings();
  });

  els.exclusionsToggleBtn.addEventListener("click", () => {
    isExclusionsOpen = !isExclusionsOpen;
    render();
  });

  els.excludeCurrentSiteBtn.addEventListener("click", () => {
    if (!activeHost) return;
    const norm = math.normalizeDomain(activeHost);
    if (math.isHostnameExcluded(norm, settings.excludedDomains)) {
      settings.excludedDomains = settings.excludedDomains.filter((d) => {
        const base = d.startsWith("*.") ? d.slice(2) : d;
        return norm !== base && !norm.endsWith(`.${base}`);
      });
    } else {
      settings.excludedDomains.push(norm);
    }
    saveSettings();
    render();
  });

  function addManualDomain() {
    const normalized = math.normalizeDomain(els.newDomainInput.value);
    if (!normalized) return;
    if (!settings.excludedDomains.includes(normalized)) {
      settings.excludedDomains.push(normalized);
      saveSettings();
    }
    els.newDomainInput.value = "";
    render();
  }

  els.addDomainBtn.addEventListener("click", addManualDomain);
  els.newDomainInput.addEventListener("keydown", (event) => {
    if (event.key === "Enter") addManualDomain();
  });

  els.resetDefaultsBtn.addEventListener("click", () => {
    settings = math.mergeSettings(null);
    saveSettings();
    render();
  });

  // --- Initial hydration on popup open ---
  chrome.commands.getAll((commands) => {
    const toggleCmd = commands.find((c) => c.name === "toggle-auto-scroll");
    if (toggleCmd && toggleCmd.shortcut) {
      els.shortcutKeyHint.textContent = toggleCmd.shortcut;
    }
  });

  chrome.tabs.query({ active: true, currentWindow: true }, (tabs) => {
    activeTab = tabs && tabs[0] ? tabs[0] : null;
    activeHost = activeTab ? parseHostname(activeTab.url) : "";

    if (activeTab && typeof activeTab.id === "number" && activeHost) {
      chrome.runtime.sendMessage(
        { type: "queryAutoScrollState", tabId: activeTab.id },
        (response) => {
          isTabAutoScrolling = Boolean(response && response.ok && response.isScrollingActive);
          render();
        }
      );
    }

    chrome.storage.sync.get(STORAGE_KEY, (stored) => {
      settings = math.mergeSettings(stored && stored[STORAGE_KEY]);
      render();
    });
  });
})();
