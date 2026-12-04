// File: extension/src/background.js (Module: ScrollCraftBackgroundWorker)
// Manifest V3 service worker managing default storage initialization, keyboard command dispatch,
// popup-to-tab auto-scroll toggles, and toolbar badge indicators (OFF / EXCL).

"use strict";

// Load shared pure helpers (`ScrollCraftMath`) into the service worker global scope.
importScripts("math.js");

const STORAGE_KEY = "settings";

/**
 * Reads persisted extension settings from `chrome.storage.sync` and merges defaults safely.
 */
async function loadSettings() {
  const stored = await chrome.storage.sync.get(STORAGE_KEY);
  return ScrollCraftMath.mergeSettings(stored[STORAGE_KEY]);
}

/**
 * Extracts hostname from a tab URL, returning empty string for non-HTTP(S) / internal browser pages.
 */
function hostnameFromUrl(rawUrl) {
  if (!rawUrl || typeof rawUrl !== "string") return "";
  try {
    const parsed = new URL(rawUrl);
    if (parsed.protocol !== "http:" && parsed.protocol !== "https:" && parsed.protocol !== "file:") {
      return "";
    }
    return parsed.hostname || "";
  } catch (_) {
    return "";
  }
}

/**
 * Updates the browser toolbar action badge for `tab` (`OFF` when disabled, `EXCL` when excluded).
 */
async function updateBadgeForTab(tab) {
  if (!tab || typeof tab.id !== "number") return;
  const settings = await loadSettings();

  if (!settings.isEnabled) {
    await chrome.action.setBadgeText({ tabId: tab.id, text: "OFF" });
    await chrome.action.setBadgeBackgroundColor({ tabId: tab.id, color: "#64748b" });
    return;
  }

  const host = hostnameFromUrl(tab.url);
  if (host && ScrollCraftMath.isHostnameExcluded(host, settings.excludedDomains)) {
    await chrome.action.setBadgeText({ tabId: tab.id, text: "EXCL" });
    await chrome.action.setBadgeBackgroundColor({ tabId: tab.id, color: "#d97706" });
    return;
  }

  await chrome.action.setBadgeText({ tabId: tab.id, text: "" });
}

/**
 * Refreshes the badge for whichever tab is currently active in the focused browser window.
 */
async function refreshActiveTabBadge() {
  const [activeTab] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  if (activeTab) {
    await updateBadgeForTab(activeTab);
  }
}

/**
 * Sends a toggle message cleanly to the top frame of `tabId`, ignoring restricted tabs (e.g. `chrome://`).
 */
async function sendToggleToTab(tabId) {
  try {
    const response = await chrome.tabs.sendMessage(
      tabId,
      { type: "toggleAutoScroll" },
      { frameId: 0 }
    );
    return { ok: true, isScrollingActive: Boolean(response && response.isScrollingActive) };
  } catch (_) {
    return { ok: false, isScrollingActive: false };
  }
}

/**
 * Ensures defaults exist and migrates legacy v1 settings in `chrome.storage.sync` to the current schema.
 */
async function ensureMigratedSettings() {
  const stored = await chrome.storage.sync.get(STORAGE_KEY);
  const raw = stored[STORAGE_KEY];
  const merged = ScrollCraftMath.mergeSettings(raw);
  if (!raw || Number(raw.schemaVersion || 1) < ScrollCraftMath.DEFAULT_SETTINGS.schemaVersion) {
    await chrome.storage.sync.set({ [STORAGE_KEY]: merged });
  }
  await chrome.storage.local.set({ [STORAGE_KEY]: merged });
}

// Seed/migrate default settings on install/reload and sync the initial toolbar badge.
chrome.runtime.onInstalled.addListener(async () => {
  await ensureMigratedSettings();
  await refreshActiveTabBadge();
});

// Keep badge accurate across browser restarts, tab switches, navigations, and settings edits.
chrome.runtime.onStartup.addListener(async () => {
  await ensureMigratedSettings();
  await refreshActiveTabBadge();
});
chrome.tabs.onActivated.addListener(async ({ tabId }) => {
  try {
    const tab = await chrome.tabs.get(tabId);
    await updateBadgeForTab(tab);
  } catch (_) {
    // Ignore tabs closed mid-query.
  }
});
chrome.tabs.onUpdated.addListener(async (_tabId, changeInfo, tab) => {
  if (changeInfo.url || changeInfo.status === "complete") {
    await updateBadgeForTab(tab);
  }
});
chrome.storage.onChanged.addListener(async (changes, areaName) => {
  if (areaName === "sync" && changes[STORAGE_KEY]) {
    await chrome.storage.local.set({ [STORAGE_KEY]: ScrollCraftMath.mergeSettings(changes[STORAGE_KEY].newValue) });
    await refreshActiveTabBadge();
  }
});

// Relay keyboard shortcut commands (default Alt+S / Option+S) to toggle auto-scroll on the active tab.
chrome.commands.onCommand.addListener(async (command) => {
  if (command !== "toggle-auto-scroll") return;
  const settings = await loadSettings();
  if (!settings.isEnabled || !settings.autoScrollEnabled || !settings.shortcutToggleEnabled) {
    return;
  }
  const [activeTab] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  if (activeTab && typeof activeTab.id === "number") {
    await sendToggleToTab(activeTab.id);
  }
});

// Handle popup queries and manual "Toggle Auto-Scroll on Current Tab" button triggers.
chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  if (!message || typeof message.type !== "string") return false;

  if (message.type === "toggleAutoScrollFromPopup") {
    (async () => {
      const targetTabId = message.tabId;
      if (typeof targetTabId !== "number") {
        sendResponse({ ok: false, isScrollingActive: false });
        return;
      }
      const result = await sendToggleToTab(targetTabId);
      sendResponse(result);
    })();
    return true;
  }

  if (message.type === "queryAutoScrollState") {
    (async () => {
      const targetTabId = message.tabId;
      if (typeof targetTabId !== "number") {
        sendResponse({ ok: false, isScrollingActive: false });
        return;
      }
      try {
        const res = await chrome.tabs.sendMessage(
          targetTabId,
          { type: "getAutoScrollState" },
          { frameId: 0 }
        );
        sendResponse({ ok: true, isScrollingActive: Boolean(res && res.isScrollingActive) });
      } catch (_) {
        sendResponse({ ok: false, isScrollingActive: false });
      }
    })();
    return true;
  }

  return false;
});
