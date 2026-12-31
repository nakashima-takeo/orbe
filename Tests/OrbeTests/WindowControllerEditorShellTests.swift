import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class WindowControllerEditorShellTests: OrbeTestCase {
  override func setUp() {
    super.setUp()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  private func launch(activeWorkspace: Int = 0, _ workspaces: [WorkspaceState]) -> WindowController
  {
    WorkspacePersistence.save(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: activeWorkspace,
        workspaces: workspaces))
    return WindowController()
  }

  private func caseDirectory(_ name: String) throws -> URL {
    let url = TestScratch.caseDir.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func tab(_ cwd: URL) -> TabState {
    TabState(cwd: cwd.path, agent: nil, explicitTitle: nil)
  }

  private func group(_ root: URL, editor: EditorState) -> GroupState {
    GroupState(root: GitWorktreeRoot.root(of: root.path), editor: editor)
  }

  func testSidebarMemoryComesFromAppStateAndAnyTabWritesItBack() throws {
    AppStatePersistence.update { $0.editorSidebar = EditorSidebarRecord(width: 300, isOpen: false) }
    let one = try caseDirectory("one")
    let two = try caseDirectory("two")
    let wc = launch([
      WorkspaceState(name: "main", rootPath: one.path, activeTab: 0, tabs: [tab(one), tab(two)])
    ])
    let first = try XCTUnwrap(wc.activeTab)
    let second = wc.current.tabs[1]

    XCTAssertEqual(wc.faces(of: first.group).view.editor.sidebar.width, 300)
    XCTAssertFalse(wc.faces(of: first.group).view.editor.sidebar.isOpen, "app-state の記憶で起きる")
    XCTAssertTrue(
      wc.faces(of: first.group).view.editor.sidebar
        === wc.faces(of: second.group).view.editor.sidebar, "アプリ全体で 1 つ")

    wc.faces(of: second.group).view.editor.toggleSidebar()
    XCTAssertTrue(wc.faces(of: first.group).view.editor.sidebar.isOpen, "どの連で開いても全連に効く")
    XCTAssertEqual(
      AppStatePersistence.load()?.editorSidebar,
      EditorSidebarRecord(
        width: 300, isOpen: true, pullRequestFilesAsTree: true),
      "開閉は app-state へ書き戻る")
    XCTAssertEqual(AppStatePersistence.load()?.preferredLanguage, "ja", "他の項目は巻き込まない")
  }

  func testMountingTabsDoesNotLetHiddenOrTerminalOnlyPanesHoldTheRootService() throws {
    let one = try caseDirectory("one")
    let two = try caseDirectory("two")
    let wc = launch([
      WorkspaceState(name: "main", rootPath: one.path, activeTab: 0, tabs: [tab(one), tab(two)])
    ])
    let visible = try XCTUnwrap(wc.activeTab)
    let hidden = wc.current.tabs[1]
    wc.session.select(1)
    wc.session.select(0)
    XCTAssertNotNil(wc.faces(of: hidden.group).view.superview, "前提: 隠れた連の器が mount されている")

    XCTAssertTrue(wc.faces(of: hidden.group).view.isHidden)
    XCTAssertFalse(wc.faces(of: hidden.group).view.editor.tree.isLive)
    XCTAssertTrue(wc.faces(of: hidden.group).view.editor.tree.entries.isEmpty, "隠れた連の面は一度も握っていない")
    XCTAssertFalse(wc.faces(of: visible.group).view.editor.tree.isLive)
    XCTAssertTrue(
      wc.faces(of: visible.group).view.editor.tree.entries.isEmpty, "端末だけの可視の連の面も、mount の瞬間に握らない")

    wc.handleWindowCommand(.toggleEditorFace)
    XCTAssertTrue(wc.faces(of: visible.group).view.editor.tree.isLive, "面が見えれば握る")
    XCTAssertNotNil(wc.faces(of: visible.group).view.editor.tree.entries[""], "握れば根の一覧が揃う")
    XCTAssertTrue(wc.faces(of: hidden.group).view.editor.tree.entries.isEmpty, "隠れた連は変わらず握らない")
  }

  func testOpeningADocumentSchedulesASave() throws {
    let dir = try caseDirectory("w")
    let a = try caseFile("w/a.txt", "a").resolvingSymlinksInPath()
    let wc = launch([
      WorkspaceState(name: "main", rootPath: dir.path, activeTab: 0, tabs: [tab(dir)])
    ])
    wc.session.flushSave()
    XCTAssertEqual(try XCTUnwrap(WorkspacePersistence.load()).workspaces[0].groups, [])
    var deadline: (@MainActor () -> Void)?
    wc.session.saveDelay.schedule = { _, fire in deadline = fire }

    try wc.faces(of: XCTUnwrap(wc.activeTab).group).openFile(a)
    try XCTUnwrap(deadline, "文書を開いても保存が予約されていない")()

    XCTAssertEqual(
      try XCTUnwrap(WorkspacePersistence.load()).workspaces[0].groups,
      [
        group(
          dir, editor: EditorState(documents: .init(open: [a.path], active: a.path), screen: .files)
        )
      ], "open_file は Files の画面を選ぶ")
  }

  func testOpenDocumentsRoundTripThroughRestoreAndSave() throws {
    let dir = try caseDirectory("repo")
    let a = try caseFile("repo/a.txt", "a").resolvingSymlinksInPath()
    let b = try caseFile("repo/b.txt", "b").resolvingSymlinksInPath()
    let c = try caseFile("repo/c.txt", "c").resolvingSymlinksInPath()
    let front = EditorState(documents: .init(open: [a.path, b.path], active: b.path))
    let recent = EditorState(documents: .init(open: [b.path, a.path], active: b.path))
    let dormant = EditorState(documents: .init(open: [c.path], active: c.path))
    let wc = launch([
      WorkspaceState(
        name: "front", rootPath: dir.path, activeTab: 0, tabs: [tab(dir)],
        groups: [group(dir, editor: front)]),
      WorkspaceState(
        name: "bg", rootPath: dir.path, activeTab: 0, tabs: [tab(dir)],
        groups: [group(dir, editor: dormant)]),
    ])
    let active = try XCTUnwrap(wc.activeTab)
    XCTAssertEqual(wc.faces(of: active.group).editor.documents.map(\.url), [b, a], "今の文書が先頭")
    XCTAssertTrue(
      wc.faces(of: active.group).view.editor.document
        === wc.faces(of: active.group).editor.activeDocument, "焦点の文書が面に載る")
    XCTAssertEqual(wc.faces(of: active.group).view.editor.document?.url, b)
    XCTAssertTrue(
      wc.faces(of: wc.workspaces[1].tabs[0].group).editor.documents.isEmpty, "背景 workspace の連は起きない")

    wc.session.flushSave()
    let saved = try XCTUnwrap(WorkspacePersistence.load())
    XCTAssertEqual(saved.workspaces[0].groups, [group(dir, editor: recent)])
    XCTAssertEqual(saved.workspaces[1].groups, [group(dir, editor: dormant)], "未消費の状態を同じ形で書き戻す")
  }

  func testOpenInNewTabOpensATerminalInTheFolderOfTheTree() throws {
    let dir = try caseDirectory("w")
    _ = try caseDirectory("w/sub")
    let wc = launch(
      activeWorkspace: 1,
      ["back", "front"].map {
        WorkspaceState(name: $0, rootPath: dir.path, activeTab: 0, tabs: [tab(dir)])
      })
    wc.handleWindowCommand(.toggleEditorFace)
    let pane = try wc.faces(of: XCTUnwrap(wc.activeTab).group).view.editor
    pumpMain(until: { pane.tree.rows.map(\.name) == ["sub"] }, "フォルダの行が出る")
    flush(wc.window)

    let menu = try XCTUnwrap(rightClick(pane.sideHost, at: treeRowPoint(0)), "メニューが出る")
    try choose(.editorMenuOpenInNewTab, in: menu)
    XCTAssertEqual(wc.workspaces.prefix(2).map(\.tabs.count), [1, 2])
    let opened = try XCTUnwrap(wc.activeTab)
    XCTAssertTrue(opened === wc.workspaces[1].tabs.last)
    XCTAssertEqual(opened.terminalBody?.cwd, pane.tree.root + "/sub")
  }

  func testTheBackgroundFetchFollowsTheWorkspacesAutoFetchSetting() throws {
    let repo = try TempGitRepo()
    let wc = launch([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [tab(repo.dir)])
    ])
    wc.handleWindowCommand(.toggleEditorFace)
    let scm = try wc.faces(of: XCTUnwrap(wc.activeTab).group).view.editor.scm
    pumpMain(until: { scm.liveFiles?.repo != nil }, "根の git dir が分かる")
    let autoFetch = ScmAutoFetch.shared(for: try XCTUnwrap(scm.liveFiles?.repo))
    pumpMain(until: { autoFetch.rules.isWanted }, "既定（オン）なら欲しがる")

    wc.session.applySetting(SettingChange(SettingKeys.scmAutoFetch, false), scope: .workspace)
    XCTAssertFalse(autoFetch.rules.isWanted, "workspace でオフにするとその場で欲しがらない")
  }
}
