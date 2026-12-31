import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerTabGroupTests {
  private func layout(_ wc: WindowController) {
    wc.window.contentView?.layoutSubtreeIfNeeded()
  }

  private func directory(_ name: String) throws -> URL {
    let url = TestScratch.caseDir.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.resolvingSymlinksInPath()
  }

  func testSwitchingWithinTheGroupOnlySwapsTheTerminal() throws {
    let wc = try restore(["/tmp/g1", "/tmp/g1"], activeTab: 0)
    let (a, b) = (wc.current.tabs[0], wc.current.tabs[1])
    let group = a.group
    XCTAssertTrue(b.group === group, "前提: 同じ連")
    layout(wc)
    pumpMain(until: { b.activated }, "隠れた兄弟が起きる")
    XCTAssertNil(wc.tabFace(of: b), "見せていない兄弟の画面を作っている")
    let size = wc.surfaceView(of: a)!.bounds.size
    XCTAssertGreaterThan(size.width, 0, "前提: 端末が実寸を持つ")
    let mounted = wc.model.content.subviews

    wc.session.select(1)

    XCTAssertTrue(wc.model.content.subviews.elementsEqual(mounted, by: ===), "器は付け替わらない")
    XCTAssertTrue(wc.faces(of: group).view.shownFace?.view === wc.tabFace(of: b)?.view)
    XCTAssertFalse(wc.tabFace(of: b)!.view.isHiddenOrHasHiddenAncestor)
    XCTAssertTrue(wc.tabFace(of: a)!.view.isHidden)
    XCTAssertEqual(wc.surfaceView(of: b)!.bounds.size, size, "見せた端末は器の寸法を持つ")
    XCTAssertTrue(wc.window.firstResponder === wc.surfaceView(of: b), "そのタブの端末へ")
  }

  func testSwitchingToAnotherGroupSwapsTheWholeView() throws {
    let wc = try restore(["/tmp/g1", "/tmp/g2"], activeTab: 0)
    let (a, b) = (wc.current.tabs[0], wc.current.tabs[1])
    wc.toggleEditorFace()

    wc.session.select(1)
    XCTAssertTrue(wc.faces(of: a.group).view.isHidden)
    XCTAssertFalse(wc.faces(of: a.group).view.isEditorOpen, "見えなくなった器は閉じる")
    XCTAssertFalse(wc.faces(of: b.group).view.isHidden)
    XCTAssertFalse(wc.faces(of: b.group).view.isEditorOpen)
    XCTAssertTrue(wc.window.firstResponder === wc.surfaceView(of: b))

    wc.session.select(0)
    XCTAssertFalse(wc.faces(of: a.group).view.isHidden)
    XCTAssertTrue(wc.faces(of: b.group).view.isHidden)
    XCTAssertFalse(wc.faces(of: a.group).view.isEditorOpen, "タブを選べば端末が出る")
    XCTAssertTrue(wc.window.firstResponder === wc.surfaceView(of: a))
  }

  func testMountingTheGroupViewDoesNotWakeDormantSiblings() throws {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: "/tmp", activeTab: 0,
          tabs: [
            TabState(cwd: "/tmp/g1", agent: nil, explicitTitle: nil),
            TabState(
              cwd: "/tmp/g1", agent: AgentSession(command: "claude", sessionId: "s-1"),
              explicitTitle: nil),
          ])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    _ = try stageFakeAgent("claude")
    let wc = WindowController(terminals: TabTerminalsFake())
    let (a, dormant) = (wc.current.tabs[0], wc.current.tabs[1])

    XCTAssertTrue(wc.faces(of: a.group).view.superview === wc.model.content, "前提: 連の器が載っている")
    XCTAssertFalse(dormant.activated, "器の mount では起きない")
    XCTAssertTrue(
      wc.faces(of: a.group).view.tabFaces.map(\.view).elementsEqual(
        [wc.tabFace(of: a)!.view], by: ===))

    pumpMain(until: { dormant.activated }, "後続 tick で起きる")
    XCTAssertNil(wc.tabFace(of: dormant), "起きただけのタブの画面を作っている")
  }

  func testCdLeavingSiblingsMovesOnlyTheTab() throws {
    let wc = try restore(["/tmp/g1", "/tmp/g1", "/tmp/g2"], activeTab: 0)
    let (a, b, c) = (wc.current.tabs[0], wc.current.tabs[1], wc.current.tabs[2])
    let old = wc.faces(of: a.group)
    XCTAssertTrue(wc.window.firstResponder === wc.surfaceView(of: a), "前提: 端末に焦点")

    a.report(.pwd("/tmp/g2"))

    XCTAssertTrue(a.group === c.group, "行き先の連へ")
    XCTAssertFalse(wc.faces(of: c.group).view.isEditorOpen, "行き先のエディターは開かない")
    XCTAssertTrue(wc.window.firstResponder === wc.surfaceView(of: a), "焦点は端末に残る")
    XCTAssertTrue(b.group === old.group, "元の連は残る")
    XCTAssertFalse(
      old.view.tabFaces.contains { $0.view === wc.tabFace(of: a)?.view }, "端末は元の器から外れる")
    XCTAssertTrue(
      wc.faces(of: c.group).view.shownFace?.view === wc.tabFace(of: a)?.view, "行き先の器で見える")

    a.report(.pwd("/tmp/g3"))

    XCTAssertFalse(a.group === c.group, "行き先が無ければ新しい連")
    XCTAssertEqual(a.groupKey, GitWorktreeRoot.root(of: "/tmp/g3"))
    XCTAssertTrue(
      wc.faces(of: c.group).view.tabFaces.allSatisfy { $0.view !== wc.tabFace(of: a)?.view })
  }

  func testCdOfTheLastTabWithoutADestinationRekeysTheGroup() throws {
    let wc = try restore(["/tmp/g1", "/tmp/g2"], activeTab: 0)
    let a = wc.current.tabs[0]
    let group = a.group
    let faces = wc.faces(of: group)

    a.report(.pwd("/tmp/g3"))

    XCTAssertTrue(a.group === group, "連はそのまま")
    XCTAssertTrue(wc.faces(of: group) === faces, "連の面もそのまま")
    XCTAssertEqual(group.key, GitWorktreeRoot.root(of: "/tmp/g3"))
    let root = MainActor.assumeIsolated { faces.view.editor.tree.root }
    XCTAssertEqual(root, group.key, "エディター面の根も付け替わる")
  }

  func testCdOfTheLastTabIntoAnExistingGroupMovesTheDocuments() throws {
    let one = try directory("one")
    let two = try directory("two")
    let a = one.appendingPathComponent("a.txt")
    let b = two.appendingPathComponent("b.txt")
    try Data("a".utf8).write(to: a)
    try Data("b".utf8).write(to: b)
    let wc = try restore([one.path, two.path], activeTab: 0)
    let (first, second) = (wc.current.tabs[0], wc.current.tabs[1])
    try wc.faces(of: first.group).openFile(a)
    try wc.faces(of: second.group).openFile(b)
    let old = wc.faces(of: first.group)

    first.report(.pwd(two.path))

    XCTAssertTrue(first.group === second.group)
    let (documents, active) = MainActor.assumeIsolated {
      (
        wc.faces(of: second.group).editor.documents.map(\.url),
        wc.faces(of: second.group).editor.activeDocument?.url
      )
    }
    XCTAssertEqual(documents, [b, a], "元の文書は末尾へ")
    XCTAssertEqual(active, b, "行き先の焦点を保つ")
    XCTAssertTrue(MainActor.assumeIsolated { old.editor.documents.isEmpty })
    XCTAssertFalse(wc.model.content.subviews.contains { $0 === old.view }, "畳まれた連の器は外れる")
  }

  func testCdWithTheSearchBarOpenKeepsTheInputTarget() throws {
    let wc = try restore(["/tmp/g1", "/tmp/g1", "/tmp/g2"], activeTab: 0)
    let (a, b, c) = (wc.current.tabs[0], wc.current.tabs[1], wc.current.tabs[2])
    let terminal = try XCTUnwrap(wc.surfaceView(of: a))
    terminal.showSearch()
    let bar = try XCTUnwrap(terminal.searchBar)
    let needle = { MainActor.assumeIsolated { bar.rootView.model.needle } }
    let fieldEditor = { () -> NSTextView? in
      guard let editor = wc.window.firstResponder as? NSTextView, editor.isDescendant(of: bar)
      else { return nil }
      return editor
    }
    pumpMain(until: { fieldEditor() != nil }, "検索欄にフォーカス")
    insertText("abc", into: wc.window)
    XCTAssertEqual(needle(), "abc", "前提: 検索欄に入る")

    wc.window.makeFirstResponder(terminal)
    a.report(.pwd("/tmp/g2"))
    XCTAssertTrue(a.group === c.group)
    XCTAssertTrue(holds(for: 0.3) { wc.window.firstResponder === terminal }, "端末に残る")

    terminal.showSearch()
    pumpMain(until: { fieldEditor() != nil }, "検索を開き直すと検索欄にフォーカス")
    fieldEditor()?.setSelectedRange(NSRange(location: 1, length: 0))
    a.report(.pwd("/tmp/g1"))
    XCTAssertTrue(a.group === b.group)
    XCTAssertTrue(holds(for: 0.3) { fieldEditor() != nil }, "検索欄に残る")
    insertText("Z", into: wc.window)
    XCTAssertEqual(needle(), "aZbc", "キャレットの位置から続けて打てる")
  }

  func testCdWhileShowingTheEditorShowsTheDestinationEditor() throws {
    let wc = try restore(["/tmp/g1", "/tmp/g1", "/tmp/g2"], activeTab: 0)
    let (a, c) = (wc.current.tabs[0], wc.current.tabs[2])
    let old = wc.faces(of: a.group)
    wc.toggleEditorFace()

    a.report(.pwd("/tmp/g2"))

    XCTAssertTrue(a.group === c.group)
    XCTAssertTrue(wc.faces(of: c.group).view.isEditorOpen, "見せ方は cd で変わらず、行き先の器でエディターが開く")
    XCTAssertFalse(old.view.isEditorOpen, "元の連の器は閉じる")
    XCTAssertTrue(
      wc.window.firstResponder === wc.faces(of: c.group).view.editor.focusTarget, "焦点は行き先のエディター")
  }

  func testCdWithinAWorktreeKeepsItsGroup() throws {
    let root = try directory("repo")
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
    let src = try directory("repo/src")
    let wc = try restore([root.path, "/tmp/g2"], activeTab: 0)
    let (a, b) = (wc.current.tabs[0], wc.current.tabs[1])
    let group = a.group
    let tree = MainActor.assumeIsolated { wc.faces(of: group).view.editor.tree }

    a.report(.pwd(src.path))
    XCTAssertTrue(a.group === group)
    XCTAssertTrue(
      MainActor.assumeIsolated { wc.faces(of: group).view.editor.tree } === tree, "ツリーも作り直さない")

    b.report(.pwd(src.path))
    XCTAssertTrue(b.group === group, "外から入ればルートの連へ")

    wc.session.openTab(workspaceIndex: wc.activeWorkspace, cwd: src.path)
    XCTAssertTrue(try XCTUnwrap(wc.activeTab).group === group, "下で開いた新しいタブもルートの連へ")
  }

  func testClosingATabInABackgroundWorkspaceRemovesItsTerminal() throws {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 1,
      workspaces: [
        WorkspaceState(
          name: "front", rootPath: "/tmp", activeTab: 0,
          tabs: [TabState(cwd: "/tmp/g1", agent: nil, explicitTitle: nil)]),
        WorkspaceState(
          name: "back", rootPath: "/tmp", activeTab: 0,
          tabs: [
            TabState(cwd: "/tmp/g2", agent: nil, explicitTitle: nil),
            TabState(cwd: "/tmp/g2", agent: nil, explicitTitle: nil),
          ]),
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let wc = WindowController(terminals: TabTerminalsFake())
    let (a, b) = (wc.current.tabs[0], wc.current.tabs[1])
    wc.session.select(1)
    wc.session.switchWorkspace(to: 0)

    wc.session.closeTab(a, origin: .controlAPI)

    XCTAssertTrue(
      wc.faces(of: b.group).view.tabFaces.map(\.view).elementsEqual(
        [wc.tabFace(of: b)!.view], by: ===))
  }
}
