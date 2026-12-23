/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at http://mozilla.org/MPL/2.0/. */

// @ts-check

/** @type {any} */
const lazy = {};
ChromeUtils.defineESModuleGetters(lazy, {
  BrowserWindowTracker: "resource:///modules/BrowserWindowTracker.sys.mjs",
  PrivateBrowsingUtils: "resource://gre/modules/PrivateBrowsingUtils.sys.mjs",
});

const kAllowedAboutUrls = new Set(["about:blank", "about:newtab"]);

/**
 * Validates a URL passed from AppleScript against safe schemes.
 *
 * @param {string} rawUrl
 * @param {object} [options]
 * @param {boolean} [options.allowEmpty]
 * @returns {string|null}
 */
export function normalizeScriptUrl(rawUrl, { allowEmpty = false } = {}) {
  const trimmed = typeof rawUrl === "string" ? rawUrl.trim() : "";
  if (!trimmed) {
    return allowEmpty ? "about:newtab" : null;
  }
  const lower = trimmed.toLowerCase();
  if (kAllowedAboutUrls.has(lower)) {
    return lower;
  }
  try {
    const parsed = new URL(trimmed);
    if (parsed.protocol === "http:" || parsed.protocol === "https:") {
      return parsed.href;
    }
  } catch {
    return null;
  }
  return null;
}

/**
 * @param {Window} win
 * @returns {string}
 */
function windowIdOf(win) {
  return win.docShell ? String(win.docShell.outerWindowID) : "";
}

/**
 * @returns {Window[]}
 */
function browserWindows() {
  const seen = new Set();
  for (const win of lazy.BrowserWindowTracker.orderedWindows) {
    seen.add(win);
  }
  for (const win of Services.wm.getEnumerator("navigator:browser")) {
    seen.add(win);
  }
  for (const win of lazy.BrowserWindowTracker.pendingWindows.keys()) {
    seen.add(win);
  }
  return [...seen].filter(
    (/** @type {Window} */ win) => win && !win.closed && win.docShell
  );
}

/**
 * @param {Window} win
 * @param {string} spaceId
 * @returns {any[]}
 */
function tabsOf(win, spaceId = "") {
  const rawTabs = workspacesAvailable(win)
    ? win.gZenWorkspaces.allStoredTabs
    : win?.gBrowser?.tabs;
  if (!rawTabs) {
    return [];
  }
  const tabs = rawTabs.filter(
    (/** @type {any} */ tab) => !tab.hasAttribute("zen-empty-tab")
  );
  if (!spaceId) {
    return tabs;
  }
  return tabs.filter(
    (/** @type {any} */ tab) => tab.getAttribute("zen-workspace-id") === spaceId
  );
}

/**
 * @param {any} tab
 */
function serializeTab(tab) {
  const currentUrl = tab.linkedBrowser?.currentURI?.spec;
  const pinnedUrl = tab._zenPinnedInitialState?.entry?.url;
  return {
    id: String(tab.linkedPanel || ""),
    title: String(tab.label || ""),
    url: String(currentUrl || pinnedUrl || ""),
    loading: Boolean(tab.hasAttribute("busy")),
    pinned: Boolean(tab.pinned),
    spaceId: String(tab.getAttribute("zen-workspace-id") || ""),
  };
}

/**
 * @param {Window} win
 * @returns {boolean}
 */
function workspacesAvailable(win) {
  const ws = win.gZenWorkspaces;
  return Boolean(ws?.workspaceEnabled && !ws.privateWindowOrDisabled);
}

/**
 * @param {Window} win
 */
function serializeWindow(win) {
  const tabs = tabsOf(win);
  const selectedIndex = win.gBrowser
    ? tabs.indexOf(win.gBrowser.selectedTab)
    : -1;
  const minimized = win.windowState === win.STATE_MINIMIZED;
  return {
    id: windowIdOf(win),
    title: String(win.document?.title || ""),
    mode: lazy.PrivateBrowsingUtils.isWindowPrivate(win) ? "private" : "normal",
    visible: !minimized && !win.document?.hidden,
    minimized,
    activeTabIndex: selectedIndex >= 0 ? selectedIndex + 1 : 0,
    activeSpaceId: workspacesAvailable(win)
      ? String(win.gZenWorkspaces.activeWorkspace || "")
      : "",
  };
}

/**
 * Main-process delegate backing macOS AppleScript support.
 */
export class ZenAppleScriptDelegate {
  QueryInterface = ChromeUtils.generateQI(["nsIZenAppleScriptDelegate"]);

  /**
   * @param {string} windowId
   * @returns {Window|null}
   */
  #findWindow(windowId) {
    if (!windowId) {
      return null;
    }
    return browserWindows().find(win => windowIdOf(win) === windowId) ?? null;
  }

  /**
   * @param {Window} win
   * @param {string} tabId
   */
  #findTab(win, tabId) {
    if (!tabId) {
      return null;
    }
    return tabsOf(win).find(tab => tab.linkedPanel === tabId) ?? null;
  }

  getWindowsJSON() {
    return JSON.stringify(browserWindows().map(serializeWindow));
  }

  /**
   * @param {string} windowId
   * @param {string} spaceId
   */
  getWindowTabsJSON(windowId, spaceId) {
    const win = this.#findWindow(windowId);
    if (!win) {
      return "[]";
    }
    return JSON.stringify(tabsOf(win, spaceId).map(serializeTab));
  }

  /**
   * @param {string} windowId
   */
  getActiveTabJSON(windowId) {
    const win = this.#findWindow(windowId);
    const tab = win?.gBrowser?.selectedTab;
    if (!tab || tab.hasAttribute("zen-empty-tab")) {
      return "null";
    }
    return JSON.stringify(serializeTab(tab));
  }

  /**
   * @param {string} windowId
   * @param {string} tabId
   */
  getTabJSON(windowId, tabId) {
    const win = this.#findWindow(windowId);
    const tab = win ? this.#findTab(win, tabId) : null;
    return tab ? JSON.stringify(serializeTab(tab)) : "null";
  }

  /**
   * @param {string} windowId
   */
  getWindowSpacesJSON(windowId) {
    const win = this.#findWindow(windowId);
    if (!win || !workspacesAvailable(win)) {
      return "[]";
    }
    const activeId = win.gZenWorkspaces.activeWorkspace;
    const spaces = win.gZenWorkspaces
      .getWorkspaces()
      .map((/** @type {any} */ ws) => ({
        id: String(ws.uuid || ""),
        title: String(ws.name || ""),
        active: ws.uuid === activeId,
      }));
    return JSON.stringify(spaces);
  }

  /**
   * @param {string} windowId
   */
  getActiveSpaceJSON(windowId) {
    const win = this.#findWindow(windowId);
    if (!win || !workspacesAvailable(win)) {
      return "null";
    }
    const activeId = win.gZenWorkspaces.activeWorkspace;
    const ws = win.gZenWorkspaces.getWorkspaceFromId(activeId);
    if (!ws) {
      return "null";
    }
    return JSON.stringify({
      id: String(ws.uuid || ""),
      title: String(ws.name || ""),
      active: true,
    });
  }

  /**
   * @param {string} windowId
   * @param {string} tabId
   * @param {string} url
   */
  setTabURL(windowId, tabId, url) {
    const normalized = normalizeScriptUrl(url, { allowEmpty: false });
    if (!normalized) {
      return false;
    }
    const win = this.#findWindow(windowId);
    const tab = win ? this.#findTab(win, tabId) : null;
    if (!win || !tab) {
      return false;
    }
    if (tab.hasAttribute("pending")) {
      win.gBrowser.insertBrowser(tab);
    }
    tab.linkedBrowser.loadURI(Services.io.newURI(normalized), {
      triggeringPrincipal: Services.scriptSecurityManager.createNullPrincipal(
        {}
      ),
    });
    return true;
  }

  /**
   * @param {string} windowId
   * @param {string} url
   * @param {string} spaceId
   * @param {number} index
   */
  createTab(windowId, url, spaceId, index) {
    const normalized = normalizeScriptUrl(url, { allowEmpty: true });
    if (!normalized) {
      return "";
    }
    const win = this.#findWindow(windowId);
    if (!win?.gBrowser) {
      return "";
    }
    if (spaceId) {
      if (
        !workspacesAvailable(win) ||
        !win.gZenWorkspaces.getWorkspaceFromId(spaceId)
      ) {
        return "";
      }
    }
    const tab = win.gBrowser.addTab(normalized, {
      triggeringPrincipal: Services.scriptSecurityManager.createNullPrincipal(
        {}
      ),
      skipAnimation: true,
      skipRoute: true,
    });
    if (spaceId && workspacesAvailable(win)) {
      win.gZenWorkspaces.moveTabsToWorkspace([tab], spaceId, { append: true });
    }
    if (index >= 0) {
      const targetTabs = tabsOf(win, spaceId);
      const withoutNew = targetTabs.filter(item => item !== tab);
      const clamped = Math.min(index, withoutNew.length);
      const anchor = withoutNew[clamped] ?? withoutNew.at(-1);
      if (anchor) {
        const allTabs = win.gBrowser.tabs;
        let targetIndex = allTabs.indexOf(anchor);
        if (targetIndex >= 0) {
          if (clamped >= withoutNew.length) {
            targetIndex += 1;
          }
          const currentIndex = allTabs.indexOf(tab);
          if (currentIndex >= 0 && currentIndex < targetIndex) {
            targetIndex -= 1;
          }
          if (targetIndex >= 0) {
            win.gBrowser.moveTabTo(tab, { tabIndex: targetIndex });
          }
        } else if (anchor.parentNode && anchor.parentNode === tab.parentNode) {
          win.gBrowser.zenHandleTabMove(tab, () => {
            anchor.parentNode.insertBefore(
              tab,
              clamped < withoutNew.length ? anchor : anchor.nextSibling
            );
          });
        }
      }
    }
    return String(tab.linkedPanel || "");
  }

  /**
   * @param {string} windowId
   * @param {string} tabId
   */
  closeTab(windowId, tabId) {
    const win = this.#findWindow(windowId);
    const tab = win ? this.#findTab(win, tabId) : null;
    if (!win || !tab) {
      return false;
    }
    win.gBrowser.removeTab(tab);
    return true;
  }

  /**
   * @param {string} windowId
   * @param {string} tabId
   */
  selectTab(windowId, tabId) {
    const win = this.#findWindow(windowId);
    const tab = win ? this.#findTab(win, tabId) : null;
    if (!win || !tab) {
      return false;
    }
    // Setting selectedTab triggers ZenSpaceManager.onBeforeTabSelect to switch
    // workspaces when the tab belongs to a different space.
    win.gBrowser.selectedTab = tab;
    return true;
  }

  /**
   * @param {string} windowId
   * @param {number} index
   */
  selectTabAtIndex(windowId, index) {
    const win = this.#findWindow(windowId);
    if (!win) {
      return false;
    }
    const tabs = tabsOf(win);
    if (index < 1 || index > tabs.length) {
      return false;
    }
    win.gBrowser.selectedTab = tabs[index - 1];
    return true;
  }

  /**
   * @param {string} windowId
   * @param {string} tabId
   */
  reloadTab(windowId, tabId) {
    const win = this.#findWindow(windowId);
    const tab = win ? this.#findTab(win, tabId) : null;
    if (!win || !tab) {
      return false;
    }
    win.gBrowser.reloadTab(tab);
    return true;
  }

  /**
   * @param {string} windowId
   * @param {string} spaceId
   */
  selectSpace(windowId, spaceId) {
    const win = this.#findWindow(windowId);
    if (!win || !workspacesAvailable(win)) {
      return false;
    }
    if (!win.gZenWorkspaces.getWorkspaceFromId(spaceId)) {
      return false;
    }
    void win.gZenWorkspaces.changeWorkspaceWithID(spaceId);
    return true;
  }

  /**
   * @param {boolean} isPrivate
   */
  createWindow(isPrivate) {
    const newWin = lazy.BrowserWindowTracker.openWindow({
      private: Boolean(isPrivate),
    });
    return newWin ? windowIdOf(newWin) : "";
  }

  /**
   * @param {string} windowId
   */
  closeWindow(windowId) {
    const win = this.#findWindow(windowId);
    if (!win) {
      return false;
    }
    win.close();
    return true;
  }

  /**
   * @param {string} windowId
   * @param {boolean} minimized
   */
  setWindowMinimized(windowId, minimized) {
    const win = this.#findWindow(windowId);
    if (!win) {
      return false;
    }
    if (minimized) {
      win.minimize();
    } else {
      win.restore();
    }
    return true;
  }
}
