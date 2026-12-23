/* Any copyright is dedicated to the Public Domain.
   https://creativecommons.org/publicdomain/zero/1.0/ */

"use strict";

const { PromiseTestUtils } = ChromeUtils.importESModule(
  "resource://testing-common/PromiseTestUtils.sys.mjs"
);
PromiseTestUtils.allowMatchingRejectionsGlobally(/menu-bookmark-tab/);

const { normalizeScriptUrl } = ChromeUtils.importESModule(
  "resource:///modules/zen/applescript/ZenAppleScript.sys.mjs"
);

add_task(async function test_normalize_script_url() {
  Assert.equal(
    normalizeScriptUrl("https://example.com/path"),
    "https://example.com/path"
  );
  Assert.equal(
    normalizeScriptUrl("  http://example.com  "),
    "http://example.com/"
  );
  Assert.equal(normalizeScriptUrl("about:blank"), "about:blank");
  Assert.equal(normalizeScriptUrl("ABOUT:NEWTAB"), "about:newtab");
  Assert.equal(normalizeScriptUrl("", { allowEmpty: true }), "about:newtab");
  Assert.equal(normalizeScriptUrl("", { allowEmpty: false }), null);
  for (const blocked of [
    "javascript:alert(1)",
    "chrome://browser/content/browser.xhtml",
    "resource:///modules/AppConstants.sys.mjs",
    "file:///etc/passwd",
    "data:text/html,<script>alert(1)</script>",
  ]) {
    Assert.equal(
      normalizeScriptUrl(blocked, { allowEmpty: true }),
      null,
      `Disallowed URL scheme should be rejected: ${blocked}`
    );
  }
});

add_task(async function test_delegate_windows_tabs_and_spaces() {
  await gZenWorkspaces.promiseInitialized;
  const delegate = Cc["@mozilla.org/zen/applescript-delegate;1"].getService(
    Ci.nsIZenAppleScriptDelegate
  );
  const winId = String(window.docShell.outerWindowID);
  const originalSpace = gZenWorkspaces.activeWorkspace;
  const secondSpace = await gZenWorkspaces.createAndSaveWorkspace(
    "Script Space",
    undefined,
    true
  );

  const windows = JSON.parse(delegate.getWindowsJSON());
  const currentWin = windows.find(entry => entry.id === winId);
  ok(currentWin, "Current browser window is returned");
  Assert.equal(currentWin.mode, "normal");
  Assert.equal(currentWin.activeSpaceId, originalSpace);

  const createdTabId = delegate.createTab(
    winId,
    "https://example.com/",
    "",
    -1
  );
  ok(createdTabId, "Created tab returns a non-empty linkedPanel ID");
  Assert.equal(
    delegate.createTab(winId, "javascript:alert(1)", "", -1),
    "",
    "Creating a tab with a disallowed URL fails"
  );
  Assert.equal(
    delegate.createTab(winId, "https://example.com/", "missing-space", -1),
    "",
    "Creating a tab in an unknown space fails"
  );

  const tabs = JSON.parse(delegate.getWindowTabsJSON(winId, ""));
  ok(
    tabs.every(tab => tab.id !== gZenWorkspaces._emptyTab?.linkedPanel),
    "Zen empty tabs are excluded"
  );
  const createdTab = tabs.find(tab => tab.id === createdTabId);
  ok(createdTab, "Created tab appears in window tabs");

  ok(
    !delegate.setTabURL(winId, createdTabId, "chrome://browser/content/"),
    "Disallowed scheme is rejected by setTabURL"
  );
  ok(
    delegate.setTabURL(winId, createdTabId, "about:blank"),
    "about:blank is accepted by setTabURL"
  );
  ok(delegate.selectTab(winId, createdTabId), "selectTab succeeds");
  Assert.equal(
    JSON.parse(delegate.getActiveTabJSON(winId)).id,
    createdTabId,
    "Active tab reflects selectTab"
  );
  ok(delegate.reloadTab(winId, createdTabId), "reloadTab succeeds");
  ok(!delegate.selectTabAtIndex(winId, 0), "0-based tab index is rejected");
  ok(
    !delegate.selectTabAtIndex(winId, tabs.length + 10),
    "Out-of-range tab index is rejected"
  );
  ok(delegate.selectTabAtIndex(winId, 1), "1-based tab index selects a tab");

  const spaces = JSON.parse(delegate.getWindowSpacesJSON(winId));
  ok(
    spaces.some(space => space.id === secondSpace.uuid),
    "Second space is listed"
  );
  const secondTabId = delegate.createTab(
    winId,
    "about:blank",
    secondSpace.uuid,
    -1
  );
  ok(secondTabId, "Created tab inside second space");
  const secondSpaceTabs = JSON.parse(
    delegate.getWindowTabsJSON(winId, secondSpace.uuid)
  );
  ok(
    secondSpaceTabs.some(tab => tab.id === secondTabId),
    "Tab filtered by space ID includes the created tab"
  );

  ok(delegate.selectSpace(winId, secondSpace.uuid), "selectSpace succeeds");
  await TestUtils.waitForCondition(
    () => gZenWorkspaces.activeWorkspace === secondSpace.uuid,
    "Active workspace switched to second space"
  );
  Assert.equal(
    JSON.parse(delegate.getActiveSpaceJSON(winId)).id,
    secondSpace.uuid
  );

  const indexedTabId = delegate.createTab(winId, "about:blank", "", 0);
  ok(indexedTabId, "Created tab at explicit index 0");
  const tabsAfterIndexedInsert = JSON.parse(
    delegate.getWindowTabsJSON(winId, "")
  );
  Assert.equal(
    tabsAfterIndexedInsert[0]?.id,
    indexedTabId,
    "Tab inserted at index 0 is placed first"
  );
  ok(delegate.closeTab(winId, indexedTabId), "Closing indexed tab succeeds");

  ok(delegate.closeTab(winId, secondTabId), "Closing space tab succeeds");
  ok(delegate.closeTab(winId, createdTabId), "Closing created tab succeeds");
  Assert.equal(delegate.getTabJSON(winId, createdTabId), "null");

  await gZenWorkspaces.changeWorkspaceWithID(originalSpace);
  await gZenWorkspaces.removeWorkspace(secondSpace.uuid);
});
