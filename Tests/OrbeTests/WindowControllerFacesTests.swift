import AppKit
import OrbeSessionLog
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class WindowControllerFacesTests: OrbeTestCase {
  override func setUp() {
    super.setUp()
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
  }

  private func restore(
    _ tabs: [TabState], groups: [GroupState] = [], rootPath: String = "/tmp"
  ) throws -> WindowController {
    try restore([
      WorkspaceState(name: "main", rootPath: rootPath, activeTab: 0, tabs: tabs, groups: groups)
    ])
  }

  private func restore(_ workspaces: [WorkspaceState]) throws -> WindowController {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0, workspaces: workspaces)
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController()
  }

  private static let plain = TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)

  func layout(_ wc: WindowController) {
    wc.window.contentView?.layoutSubtreeIfNeeded()
  }

  private func settle(_ tab: WorkspaceTab, in wc: WindowController) {
    pumpMain(until: { !wc.faces(of: tab.group).view.isFading }, timeout: 2, "開閉の動きが終わる")
  }

  func testToggleEditorFaceOpensAndClosesTheEditorAndMovesFocus() throws {
    let wc = WindowController()
    let tab = try XCTUnwrap(wc.activeTab)

    wc.handleWindowCommand(.toggleEditorFace)
    XCTAssertTrue(wc.faces(of: tab.group).view.isEditorOpen)
    XCTAssertTrue(
      wc.window.firstResponder === wc.faces(of: tab.group).view.editor,
      "エディター pane が first responder")
    settle(tab, in: wc)
    XCTAssertTrue(wc.tabFace(of: tab)!.view.isHiddenOrHasHiddenAncestor, "開き終われば下の端末を見せない")

    wc.handleWindowCommand(.toggleEditorFace)
    XCTAssertFalse(wc.faces(of: tab.group).view.isEditorOpen)
    XCTAssertTrue(wc.window.firstResponder === wc.surfaceView(of: tab), "端末 surface へ戻る")
    settle(tab, in: wc)
    XCTAssertTrue(wc.faces(of: tab.group).view.editor.isHiddenOrHasHiddenAncestor)
  }

  func testOpeningAndClosingNeverResizesTheTerminal() throws {
    let wc = WindowController()
    let tab = try XCTUnwrap(wc.activeTab)
    layout(wc)
    let size = wc.surfaceView(of: tab)!.bounds.size
    XCTAssertGreaterThan(size.width, 0, "前提: 端末が実サイズを持つ")

    wc.handleWindowCommand(.toggleEditorFace)
    settle(tab, in: wc)
    layout(wc)
    XCTAssertEqual(wc.surfaceView(of: tab)!.bounds.size, size, "開いても変わらない")

    wc.window.setContentSize(NSSize(width: 1000, height: 600))
    layout(wc)
    let content = wc.model.content.bounds.size
    XCTAssertEqual(wc.surfaceView(of: tab)!.bounds.size, content, "覆われている間も窓の resize に追従する")

    wc.handleWindowCommand(.toggleEditorFace)
    settle(tab, in: wc)
    layout(wc)
    XCTAssertEqual(wc.surfaceView(of: tab)!.bounds.size, content, "閉じても変わらない")
  }

  func testCommandEInAWorkspaceWithoutTabsOpensANewTabAtTheRootInTheEditor() throws {
    let root = TestScratch.caseDir.path
    let wc = try restore([], rootPath: root)
    XCTAssertNil(wc.activeTab, "前提: 選んでいるタブが無い")

    XCTAssertTrue(wc.window.performKeyEquivalent(with: .key("e")))

    let tab = try XCTUnwrap(wc.activeTab, "新しいタブが選ばれる")
    XCTAssertEqual(wc.current.tabs.count, 1)
    XCTAssertEqual(tab.cwd, root, "workspace の root で開く")
    XCTAssertTrue(wc.faces(of: tab.group).view.isEditorOpen, "エディターで表示される")
    XCTAssertFalse(wc.faces(of: tab.group).view.isFading, "開くアニメーションを付けずに即時に表示される")
    XCTAssertTrue(
      wc.window.firstResponder === wc.faces(of: tab.group).view.editor.focusTarget, "フォーカスはエディターへ移る"
    )
  }

  @MainActor
  func testSelectingATabClosesTheEditorAndKeepsItsDocuments() throws {
    let wc = WindowController()
    let tab = try XCTUnwrap(wc.activeTab)
    let document = try wc.faces(of: tab.group).editor.open(try caseFile("a.txt", "a"), as: .pinned)
    let reopen = {
      wc.handleWindowCommand(.toggleEditorFace)
      XCTAssertTrue(wc.faces(of: tab.group).view.isEditorOpen)
    }

    reopen()
    wc.session.select(0)
    XCTAssertFalse(wc.faces(of: tab.group).view.isEditorOpen, "今のタブのクリックで閉じる")
    XCTAssertTrue(wc.window.firstResponder === wc.surfaceView(of: tab))

    reopen()
    XCTAssertTrue(wc.faces(of: tab.group).view.editor.document === document, "開き直すと元の文書")
    wc.session.newTab()
    let sibling = try XCTUnwrap(wc.activeTab)
    XCTAssertTrue(sibling.group === tab.group, "前提: 同じ連")
    XCTAssertFalse(wc.faces(of: tab.group).view.isEditorOpen, "新しいタブは端末で出る")
    XCTAssertTrue(wc.window.firstResponder === wc.surfaceView(of: sibling))

    reopen()
    wc.session.prevTab()
    XCTAssertTrue(wc.activeTab === tab)
    XCTAssertFalse(wc.faces(of: tab.group).view.isEditorOpen, "巡回のキーで閉じる")
    XCTAssertTrue(wc.window.firstResponder === wc.surfaceView(of: tab))

    reopen()
    _ = wc.session.controlFocusTab(tabId: tab.id)
    XCTAssertFalse(wc.faces(of: tab.group).view.isEditorOpen, "今のタブへの focus_tab で閉じる")
    XCTAssertTrue(wc.window.firstResponder === wc.surfaceView(of: tab))
  }

  func testOnlyClosingTheShownTabClosesTheEditor() throws {
    let wc = try restore([Self.plain, Self.plain, Self.plain])
    let (a, b, c) = (wc.current.tabs[0], wc.current.tabs[1], wc.current.tabs[2])
    wc.handleWindowCommand(.findInProject)
    pumpMain(until: { wc.faces(of: a.group).view.editor.focusIsInSidebar }, "前提: 検索パネルの入力欄にフォーカス")
    let field = wc.window.firstResponder

    wc.closeTab(c)
    XCTAssertTrue(wc.faces(of: a.group).view.isEditorOpen, "選んでいないタブが閉じてもエディターのまま")
    XCTAssertTrue(wc.window.firstResponder === field, "選んでいないタブが閉じても、打っている欄のまま")

    wc.session.openTab(workspaceIndex: wc.activeWorkspace, cwd: "/tmp", selection: .unselected)
    XCTAssertTrue(wc.faces(of: a.group).view.isEditorOpen, "選ばずに足したタブではエディターのまま")

    wc.closeTab(a)
    XCTAssertTrue(wc.activeTab === b)
    XCTAssertFalse(wc.faces(of: b.group).view.isEditorOpen, "見ているタブを閉じれば隣の端末")
    XCTAssertTrue(wc.window.firstResponder === wc.surfaceView(of: b))
  }

  func testSwitchingWorkspacesShowsTheTerminal() throws {
    let wc = try restore([
      WorkspaceState(name: "a", rootPath: "/tmp", activeTab: 0, tabs: [Self.plain]),
      WorkspaceState(name: "b", rootPath: "/tmp", activeTab: 0, tabs: [Self.plain]),
    ])
    let a = try XCTUnwrap(wc.activeTab)
    wc.toggleEditorFace()

    wc.session.switchWorkspace(to: 1)
    let b = try XCTUnwrap(wc.activeTab)
    XCTAssertFalse(wc.faces(of: b.group).view.isEditorOpen)
    XCTAssertFalse(wc.faces(of: a.group).view.isEditorOpen, "content から外れた器は閉じている")
    XCTAssertTrue(wc.window.firstResponder === wc.surfaceView(of: b))

    wc.session.switchWorkspace(to: 0)
    XCTAssertFalse(wc.faces(of: a.group).view.isEditorOpen)
    XCTAssertTrue(wc.window.firstResponder === wc.surfaceView(of: a))
  }

  func testHelpDismissReturnsFocusToTheEditorPane() throws {
    let wc = WindowController()
    let tab = try XCTUnwrap(wc.activeTab)
    wc.handleWindowCommand(.toggleEditorFace)

    wc.showHelp()
    wc.window.makeFirstResponder(nil)
    XCTAssertFalse(
      wc.window.firstResponder === wc.faces(of: tab.group).view.editor, "前提: 焦点はヘルプ側にある")
    wc.dismissHelp()
    nextTurn()

    XCTAssertTrue(wc.faces(of: tab.group).view.isEditorOpen)
    XCTAssertTrue(wc.window.firstResponder === wc.faces(of: tab.group).view.editor)
  }

  @MainActor
  func testAnOldRecordWithFacesWakesClosedWithItsDocuments() throws {
    let file = try caseFile("a.txt", "a")
    let root = GitWorktreeRoot.root(of: TestScratch.caseDir.path)
    let json = """
      {"version":\(WorkspacePersistence.version),"activeWorkspace":0,"workspaces":[\
      {"name":"main","rootPath":"/tmp","activeTab":0,"tabs":[{"kind":"terminal","cwd":"\(TestScratch.caseDir.path)"}],\
      "groups":[{"root":"\(root)","faces":{"editorRatio":0.5,"focus":"editor"},\
      "editor":{"open":["\(file.path)"],"active":"\(file.path)"}}]}]}
      """
    try Data(json.utf8).write(to: workspacesFile())
    let wc = WindowController()
    let tab = try XCTUnwrap(wc.activeTab)

    XCTAssertFalse(wc.faces(of: tab.group).view.isEditorOpen, "端末で起きる")
    XCTAssertTrue(wc.window.firstResponder === wc.surfaceView(of: tab))

    wc.toggleEditorFace()
    XCTAssertEqual(
      wc.faces(of: tab.group).view.editor.document?.url.resolvingSymlinksInPath(),
      file.resolvingSymlinksInPath(),
      "開いていた文書が戻る")
  }

  func testCloseTabCommandClosesTheActiveTabAsAGesture() throws {
    let wc = try restore([TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)])
    let tab = try XCTUnwrap(wc.activeTab)
    wc.deliverReport(
      tab: tab, report: AgentHookReport(agent: "claude", state: "idle", sessionId: "s-1"))

    wc.handleWindowCommand(.closeTab)
    nextTurn()

    XCTAssertTrue(wc.current.tabs.isEmpty, "アクティブタブが閉じる")
    let events = try SessionLogReader.read(XCTUnwrap(AgentSessionLog.fileURL)).events
    XCTAssertEqual(events.last?.closeOrigin, .gesture, "⌘W は人のジェスチャとして記録される")
  }

  func testLocationFollowsWhatIsShown() throws {
    let root = TestScratch.caseDir
      .appendingPathComponent("orbe-faces-\(UUID().uuidString)")
    let src = root.appendingPathComponent("src")
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
    let wc = try restore(
      [TabState(cwd: src.path, agent: nil, explicitTitle: nil)], rootPath: root.path)

    wc.flushChrome()
    XCTAssertEqual(wc.statusModel.location, [.dim(src.path)], "端末は cwd 1 本（弱く）")

    wc.handleWindowCommand(.toggleEditorFace)
    wc.flushChrome()
    let normalizedRoot = GitWorktreeRoot.normalizedPath(root.path)
    XCTAssertEqual(
      wc.statusModel.location, [.dim(normalizedRoot)], "エディターで文書が無ければ根だけ（dim）")

    let file = src.appendingPathComponent("a.txt")
    try Data("x".utf8).write(to: file)
    try wc.faces(of: XCTUnwrap(wc.activeTab).group).openFile(file)
    wc.flushChrome()
    XCTAssertEqual(
      wc.statusModel.location, [.dim(normalizedRoot + "/"), .text("src/a.txt")],
      "根の下の文書は根（dim）＋相対パス（text）")

    let outside = TestScratch.caseDir.appendingPathComponent("o.txt")
    try Data("x".utf8).write(to: outside)
    try wc.faces(of: XCTUnwrap(wc.activeTab).group).openFile(outside)
    wc.flushChrome()
    XCTAssertEqual(
      wc.statusModel.location, [.text(outside.resolvingSymlinksInPath().path)], "根の外の文書は絶対パス 1 本")

    let faces = try wc.faces(of: XCTUnwrap(wc.activeTab).group)
    MainActor.assumeIsolated { faces.editor.selectScreen(.changes) }
    wc.flushChrome()
    XCTAssertEqual(wc.statusModel.location, [.dim(normalizedRoot)], "Changes の画面は根だけ")
  }

  func testLocationPartsAbbreviateBeforeAddingTheSeparator() {
    let home = NSHomeDirectory()
    XCTAssertEqual(
      StatusRowModel.parts(of: .file(root: home + "/dev", relative: "a/b.swift")),
      [.dim("~/dev/"), .text("a/b.swift")])
    XCTAssertEqual(StatusRowModel.parts(of: .root(home)), [.dim("~")])
    XCTAssertEqual(StatusRowModel.parts(of: .cwd(home + "/x")), [.dim("~/x")])
    XCTAssertEqual(
      StatusRowModel.parts(of: .absolute("/private/var/y")), [.text("/private/var/y")],
      "根の外の文書だけ強く")
  }

  func testPullRequestLocationPartsAreTheNumberAndTheRoot() {
    XCTAssertEqual(
      StatusRowModel.parts(of: .pullRequest(number: 9, root: NSHomeDirectory() + "/dev")),
      [.accent("PR #9"), .dim(" · ~/dev")])
  }
}
