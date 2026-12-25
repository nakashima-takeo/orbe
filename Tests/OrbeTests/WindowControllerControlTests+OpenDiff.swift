import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerControlTests {
  func testOpenDiffShowsTheDiffAndFocusesIt() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "changed\n")
    let wc = try restore(
      activeWorkspace: 0,
      [tabbed("main", tabs: [TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])])
    let tabId = try XCTUnwrap(wc.controlListTabs(workspaceId: nil).get()[0]["tabId"] as? Int)
    let tab = try XCTUnwrap(wc.controlResolveTab(tabId))
    let pane = tab.group.view.editor
    MainActor.assumeIsolated { tab.group.editor.selectScreen(.files) }

    let result = wc.controlOpenDiff(tabId: tabId, path: "a.txt", kind: .workingTree)
    guard case .success = result else { return XCTFail("\(result)") }
    XCTAssertTrue(tab.group.view.isEditorOpen, "エディターが開く")
    let opened = try XCTUnwrap(MainActor.assumeIsolated { pane.diff }, "Files の画面からでも本体に出る")
    XCTAssertEqual(
      MainActor.assumeIsolated { opened.id },
      EditorDiff.Key(root: repo.root, path: "a.txt", kind: .workingTree), "根と根からの相対パスの diff")
    pumpMain(
      until: { MainActor.assumeIsolated { pane.diff?.content == .ready } }, "中身が届く")
    pumpMain(
      until: {
        MainActor.assumeIsolated {
          pane.scm.selection == .file(.changes, "a.txt")
        }
      }, "左の列でその行を選ぶ")
    _ = wc.controlOpenDiff(tabId: tabId, path: repo.url("a.txt").path, kind: .workingTree)
    XCTAssertTrue(wc.window.firstResponder === pane.focusTarget, "開き直すと diff の面へフォーカス")
    XCTAssertTrue(
      MainActor.assumeIsolated { tab.group.editor.diff(on: .changes) } === opened, "同じ diff は開き直さない"
    )
  }

  func testOpenDiffWhileTheChangesListHoldsTheFocusPutsTheFocusOnTheDiff() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "changed\n")
    try repo.write("b.txt", "new\n")
    let wc = try restore(
      activeWorkspace: 0,
      [tabbed("main", tabs: [TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])])
    let tabId = try XCTUnwrap(wc.controlListTabs(workspaceId: nil).get()[0]["tabId"] as? Int)
    let tab = try XCTUnwrap(wc.controlResolveTab(tabId))
    let pane = tab.group.view.editor
    nextTurn()
    MainActor.assumeIsolated { tab.group.editor.selectScreen(.files) }
    wc.handleWindowCommand(.toggleEditorFace)
    XCTAssertTrue(MainActor.assumeIsolated { pane.sidebar.isOpen }, "前提: 左の列を開いている")
    pane.switchScreen(.changes)
    XCTAssertTrue(MainActor.assumeIsolated { pane.scm.layout.items.isEmpty }, "前提: 列の行はまだ無い")
    XCTAssertEqual(pane.heldListFocus, .changes, "前提: 行を待って焦点を預かる")

    let result = wc.controlOpenDiff(tabId: tabId, path: "b.txt", kind: .workingTree)
    guard case .success = result else { return XCTFail("\(result)") }
    pumpMain(
      until: {
        MainActor.assumeIsolated { !pane.scm.layout.items.isEmpty && pane.diff?.content == .ready }
      }, "行と中身が出る")
    nextTurn()
    XCTAssertTrue(wc.window.firstResponder === pane.focusTarget, "焦点は diff の本文に着く")
  }

  func testOpenDiffTakesAFileGoneWithItsParentDirectory() throws {
    let repo = try TempGitRepo()
    XCTAssertTrue(repo.root.hasPrefix("/var/"), "前提: 根は /private を畳んだ綴り")
    try repo.write("sub/b.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "sub"]).isSuccess)
    try FileManager.default.removeItem(at: repo.dir.appendingPathComponent("sub"))
    let wc = try restore(
      activeWorkspace: 0,
      [tabbed("main", tabs: [TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])])
    let tabId = try XCTUnwrap(wc.controlListTabs(workspaceId: nil).get()[0]["tabId"] as? Int)
    let tab = try XCTUnwrap(wc.controlResolveTab(tabId))

    let result = wc.controlOpenDiff(
      tabId: tabId, path: "/private" + repo.root + "/sub/b.txt", kind: .workingTree)
    guard case .success = result else { return XCTFail("\(result)") }
    XCTAssertEqual(
      MainActor.assumeIsolated { tab.group.editor.diff(on: .changes)?.id },
      EditorDiff.Key(root: repo.root, path: "sub/b.txt", kind: .workingTree))
  }

  func testOpenDiffErrors() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main")])
    let tabId = try XCTUnwrap(wc.controlListTabs(workspaceId: nil).get()[0]["tabId"] as? Int)
    if case .failure(let error) = wc.controlOpenDiff(tabId: 999_999, path: "/tmp/x", kind: .staged)
    {
      XCTAssertEqual(error.code, -32004)
    } else {
      XCTFail("未知のタブ")
    }
    let outside = try caseFile("plain.txt", "x")
    if case .failure(let error) = wc.controlOpenDiff(
      tabId: tabId, path: outside.path, kind: .workingTree)
    {
      XCTAssertEqual(error.code, -32000, "git 管理外")
    } else {
      XCTFail("git 管理外は断る")
    }
  }

  func testOpenDiffRefusesAPathInAnotherWorktree() throws {
    let repo = try TempGitRepo()
    let other = try TempGitRepo()
    try other.write("a.txt", "changed\n")
    let wc = try restore(
      activeWorkspace: 0,
      [tabbed("main", tabs: [TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])])
    let tabId = try XCTUnwrap(wc.controlListTabs(workspaceId: nil).get()[0]["tabId"] as? Int)
    let tab = try XCTUnwrap(wc.controlResolveTab(tabId))
    MainActor.assumeIsolated { tab.group.editor.selectScreen(.files) }

    let path = other.url("a.txt").path
    guard
      case .failure(let error) = wc.controlOpenDiff(tabId: tabId, path: path, kind: .workingTree)
    else { return XCTFail("別の worktree は断る") }
    XCTAssertEqual(error.code, -32000)
    XCTAssertEqual(error.message, "not in the tab's worktree: \(path)")
    XCTAssertNil(MainActor.assumeIsolated { tab.group.editor.diff(on: .changes) }, "diff は開かない")
    XCTAssertEqual(MainActor.assumeIsolated { tab.group.editor.screen }, .files, "画面は変わらない")
  }
}
