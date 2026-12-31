import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerControlTests {
  func testOpenFileShowsTheEditorAndFocusesTheTab() throws {
    let dir = TestScratch.caseDir
    let url = try caseFile("note.md", "# hi\n")
    let wc = try restore(
      activeWorkspace: 0,
      [
        tabbed(
          "main",
          tabs: [
            TabState(cwd: dir.path, agent: nil, explicitTitle: nil),
            TabState(cwd: dir.path, agent: nil, explicitTitle: nil),
          ])
      ])
    let tabs = try wc.session.controlListTabs(workspaceId: nil).get()
    let second = try XCTUnwrap(tabs[1]["tabId"] as? Int)
    let tab = try XCTUnwrap(wc.session.controlResolveTab(second))
    XCTAssertFalse(wc.faces(of: tab.group).view.isEditorOpen)

    let result = wc.controlOpenFile(tabId: second, path: "note.md")
    guard case .success = result else { return XCTFail("\(result)") }
    XCTAssertTrue(wc.faces(of: tab.group).view.isEditorOpen, "エディターが開く")
    let opened = MainActor.assumeIsolated { wc.faces(of: tab.group).editor.activeDocument?.url }
    XCTAssertEqual(opened, url.resolvingSymlinksInPath())
    XCTAssertTrue(
      try wc.session.controlListTabs(workspaceId: nil).get()[1]["active"] as? Bool == true,
      "そのタブが選ばれる")
    XCTAssertTrue(
      wc.window.firstResponder === wc.faces(of: tab.group).view.editor.focusTarget, "テキスト面へフォーカス")
  }

  func testOpenFileOnADormantTabKeepsTheRequestedDocumentActiveThroughRestore() throws {
    let dir = TestScratch.caseDir
    let a = try caseFile("a.txt", "a").resolvingSymlinksInPath()
    let c = try caseFile("c.txt", "c").resolvingSymlinksInPath()
    let wc = try restore(
      activeWorkspace: 0,
      [
        tabbed("main"),
        WorkspaceState(
          name: "bg", rootPath: dir.path, activeTab: 0,
          tabs: [
            TabState(cwd: dir.path, agent: nil, explicitTitle: nil)
          ],
          groups: [
            GroupState(
              root: GitWorktreeRoot.root(of: dir.path),
              editor: EditorState(documents: .init(open: [a.path], active: a.path)))
          ]),
      ])
    let tab = wc.workspaces[1].tabs[0]
    XCTAssertTrue(
      MainActor.assumeIsolated { wc.faces(of: tab.group).editor.documents.isEmpty }, "前提: まだ起きていない")

    let result = wc.controlOpenFile(tabId: tab.id, path: c.path)
    guard case .success = result else { return XCTFail("\(result)") }

    XCTAssertEqual(wc.activeWorkspace, 1, "そのタブの workspace が前面に出る")
    let (documents, active) = MainActor.assumeIsolated {
      (
        wc.faces(of: tab.group).editor.documents.map(\.url),
        wc.faces(of: tab.group).editor.activeDocument?.url
      )
    }
    XCTAssertEqual(active, c, "要求した文書が焦点のまま（復元が奪わない）")
    XCTAssertEqual(Set(documents), [a, c], "前回開いていた文書も戻る")
    let shown = MainActor.assumeIsolated { wc.faces(of: tab.group).view.editor.document?.url }
    XCTAssertEqual(shown, c, "面に載っているのも要求した文書")
    XCTAssertTrue(wc.faces(of: tab.group).view.isEditorOpen, "移り先でエディターが開く")
  }

  func testOpenFileErrors() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main")])
    let tabId = try XCTUnwrap(
      try wc.session.controlListTabs(workspaceId: nil).get()[0]["tabId"] as? Int)
    let tab = try XCTUnwrap(wc.session.controlResolveTab(tabId))

    if case .failure(let error) = wc.controlOpenFile(tabId: 999_999, path: "/tmp/x") {
      XCTAssertEqual(error.code, -32004)
    } else {
      XCTFail("未知のタブは -32004")
    }
    if case .failure(let error) = wc.controlOpenFile(tabId: tabId, path: "/nonexistent/x.txt") {
      XCTAssertEqual(error.code, -32000)
      XCTAssertEqual(error.message, "cannot read: /nonexistent/x.txt")
    } else {
      XCTFail("開けないファイルは -32000")
    }
    let binary = TestScratch.caseDir.appendingPathComponent("bin")
    try Data([0xff, 0xfe, 0xc3]).write(to: binary)
    if case .failure(let error) = wc.controlOpenFile(tabId: tabId, path: binary.path) {
      XCTAssertEqual(error.code, -32000)
      XCTAssertEqual(error.message, "not UTF-8: \(binary.path)")
    } else {
      XCTFail("UTF-8 でないファイルは -32000")
    }
    XCTAssertFalse(wc.faces(of: tab.group).view.isEditorOpen, "失敗ではエディターは開かない")
    XCTAssertNil(MainActor.assumeIsolated { wc.faces(of: tab.group).editor.activeDocument })
  }

  func testOpenFileContinuesToOpenDotGitConfig() throws {
    let repo = try TempGitRepo()
    let wc = try restore(
      activeWorkspace: 0,
      [tabbed("main", tabs: [TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])])
    let tabId = try XCTUnwrap(
      try wc.session.controlListTabs(workspaceId: nil).get()[0]["tabId"] as? Int)
    let tab = try XCTUnwrap(wc.session.controlResolveTab(tabId))

    let result = wc.controlOpenFile(tabId: tabId, path: ".git/config")
    guard case .success = result else { return XCTFail("open_file は .git/config を開ける: \(result)") }
    XCTAssertTrue(wc.faces(of: tab.group).view.isEditorOpen)
    XCTAssertEqual(
      MainActor.assumeIsolated { wc.faces(of: tab.group).editor.activeDocument?.url },
      repo.url(".git/config").resolvingSymlinksInPath())
  }
}
