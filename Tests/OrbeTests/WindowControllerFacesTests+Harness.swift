import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// タブ未選択時（ボード選択中）の ⌘E と休眠ハーネスタブの契約を守る。
///
/// 壊れると何が起きるか。ボード選択中に ⌘E を押したとき、root 連の左端にある休眠ハーネスタブが
/// 無断で起床・ACP 再開接続され、あるいは DB 正本 cwd が別 worktree へ乖離したタブが選ばれて
/// 意図しない worktree のエディターが開く。
@MainActor
extension WindowControllerFacesTests {
  private func makeBoardWorkspaceController(tabs: [TabState]) throws -> WindowController {
    let homeId = UUID()
    let home = WorkspaceState(
      name: "Home", rootPath: HomeFolder.url.path, activeTab: 0,
      boardSelected: true, tabs: tabs, id: homeId)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [home], homeWorkspaceId: homeId)
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController(window: OrbeWindowFake())
  }

  /// root 連が `[休眠ハーネス, 端末]` のとき、ボード選択中の ⌘E は休眠ハーネスを起こさず端末タブをエディターで開く。
  func testCommandEFromBoardSkipsDormantHarnessAndPicksTerminalTab() throws {
    let root = HomeFolder.url.path
    let wc = try makeBoardWorkspaceController(tabs: [
      .harness(cwd: root, conversationId: UUID()),
      .terminal(cwd: root),
    ])
    defer { wc.finalizeHarnessForTermination() }

    let dormant = wc.current.tabs[0]
    let terminal = wc.current.tabs[1]
    XCTAssertEqual(wc.current.selection, .board)
    XCTAssertFalse(dormant.activated)

    wc.toggleEditorFace()

    XCTAssertTrue(wc.activeTab === terminal, "休眠ハーネスを避けて端末タブを選ぶ")
    XCTAssertTrue(wc.editorShownTab === terminal)
    XCTAssertTrue(terminal.group.view.isEditorOpen)
    XCTAssertFalse(dormant.activated, "休眠ハーネスタブを起こさない")
    XCTAssertEqual(wc.current.tabs.count, 2, "既存タブを使えるため新規タブを増やさない")
  }

  /// root 連が `[休眠ハーネス, 活性化済みハーネス]` のとき、ボード選択中の ⌘E は活性化済みハーネスを選ぶ。
  func testCommandEFromBoardPicksActivatedHarnessOverDormantHarness() throws {
    let root = HomeFolder.url.path
    let wc = try makeBoardWorkspaceController(tabs: [
      .harness(cwd: root, conversationId: UUID()),
      .harness(cwd: root, conversationId: UUID()),
    ])
    defer { wc.finalizeHarnessForTermination() }

    let dormant = wc.current.tabs[0]
    let activeHarness = wc.current.tabs[1]
    wc.select(1)
    XCTAssertTrue(activeHarness.activated)
    XCTAssertFalse(dormant.activated)

    wc.statusModel.onSelectBoard()
    XCTAssertEqual(wc.current.selection, .board)

    wc.toggleEditorFace()

    XCTAssertTrue(wc.activeTab === activeHarness, "活性化済みハーネスタブを選ぶ")
    XCTAssertTrue(wc.editorShownTab === activeHarness)
    XCTAssertTrue(activeHarness.group.view.isEditorOpen)
    XCTAssertFalse(dormant.activated, "休眠ハーネスタブを起こさない")
    XCTAssertEqual(wc.current.tabs.count, 2)
  }

  /// root 連が休眠ハーネスタブのみのとき、ボード選択中の ⌘E は休眠ハーネスを起こさず新規シェルタブをエディターで開く。
  func testCommandEFromBoardWithOnlyDormantHarnessOpensNewShellInEditor() throws {
    let root = HomeFolder.url.path
    let otherDir = TestScratch.caseDir.appendingPathComponent("diverged-wt", isDirectory: true)
    try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
    let dormantId = UUID()
    do {
      let store = HarnessConversationStore.open(pruneOnOpen: false)
      defer { store.close() }
      let now = Date(timeIntervalSince1970: 1_760_000_000)
      XCTAssertTrue(
        store.syncConversation(
          .init(
            conversationId: dormantId.uuidString, cwd: otherDir.path,
            workspaceId: UUID(), workspaceRootPath: otherDir.path,
            title: "乖離会話", createdAt: now, updatedAt: now, clearClosure: false,
            sessions: [
              .init(
                id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
                model: nil, agentSessionId: "agent-s1", startSeq: 0, newEntries: [])
            ])))
    }

    let wc = try makeBoardWorkspaceController(tabs: [
      .harness(cwd: root, conversationId: dormantId)
    ])
    defer { wc.finalizeHarnessForTermination() }

    let dormant = wc.current.tabs[0]
    XCTAssertEqual(wc.current.selection, .board)
    XCTAssertFalse(dormant.activated)

    wc.toggleEditorFace()

    let opened = try XCTUnwrap(wc.activeTab)
    XCTAssertFalse(opened === dormant, "休眠ハーネスタブを選ばない")
    XCTAssertTrue(opened.isTerminal, "新規シェルタブを開く")
    XCTAssertEqual(opened.cwd, root, "workspace の root で開く")
    XCTAssertTrue(wc.editorShownTab === opened)
    XCTAssertTrue(opened.group.view.isEditorOpen)
    XCTAssertFalse(dormant.activated, "休眠ハーネスタブは休眠のまま維持する")
    XCTAssertEqual(wc.current.tabs.count, 2)
  }

  /// 同じ連に混在する端末タブとハーネスタブを切り替えると、エディター面の `underlayKind` が
  /// 上のバーの写しと Files 空状態ルートへ即時同期される。
  func testEditorUnderlayKindTracksTerminalAndHarnessTabsInSharedGroup() throws {
    let root = TestScratch.caseDir.path
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: root, activeTab: 0,
          tabs: [
            .terminal(cwd: root),
            .harness(cwd: root, conversationId: UUID()),
          ])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let wc = WindowController(window: OrbeWindowFake())
    defer { wc.finalizeHarnessForTermination() }

    let terminal = wc.current.tabs[0]
    let harness = wc.current.tabs[1]
    XCTAssertTrue(terminal.group === harness.group, "前提: 同じ連")
    let editor = terminal.group.view.editor

    wc.toggleEditorFace()
    XCTAssertEqual(editor.underlayKind, .terminal)
    XCTAssertEqual(editor.shell.underlayKind, .terminal)
    XCTAssertEqual(editor.faceHost.rootView.underlayKind, .terminal)

    wc.select(1)
    wc.toggleEditorFace()
    XCTAssertEqual(editor.underlayKind, .harness)
    XCTAssertEqual(editor.shell.underlayKind, .harness)
    XCTAssertEqual(editor.faceHost.rootView.underlayKind, .harness)

    wc.showInEditor(terminal)
    XCTAssertEqual(editor.underlayKind, .terminal)
    XCTAssertEqual(editor.shell.underlayKind, .terminal)
    XCTAssertEqual(editor.faceHost.rootView.underlayKind, .terminal)
  }

  /// エディター面の `EditorBarRoot`（`EditorPeekHint`）と `EditorEmptyView` が直下タブ種別と日英 L10n で
  /// 実ウィンドウ AX ツリー上に正しい文言を描画し分けることを守る。
  func testEditorBarPeekHintAndEmptyViewRenderLocalizedUnderlayLabelsInWindow() throws {
    enableSwiftUIAccessibility()
    let root = TestScratch.caseDir.path
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: root, activeTab: 0,
          tabs: [
            .terminal(cwd: root),
            .harness(cwd: root, conversationId: UUID()),
          ])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let window = OrbeWindowFake()
    window.setContentSize(NSSize(width: 960, height: 600))
    let wc = WindowController(window: window)
    defer { wc.finalizeHarnessForTermination() }
    _ = holdUntilTestEnds(window)

    struct UnderlayLabelCase {
      let lang: Language
      let termPeek: String
      let termBack: String
      let harnessPeek: String
      let harnessBack: String
    }

    let terminal = wc.current.tabs[0]
    let cases: [UnderlayLabelCase] = [
      .init(
        lang: .ja, termPeek: "端末を表示", termBack: "ターミナルへ戻る",
        harnessPeek: "ハーネスを表示", harnessBack: "ハーネスへ戻る"),
      .init(
        lang: .en, termPeek: "Show Terminal", termBack: "Back to terminal",
        harnessPeek: "Show Harness", harnessBack: "Back to harness"),
    ]
    for item in cases {
      wc.localization.language = item.lang
      wc.showInEditor(terminal)
      let termTexts = try accessibilityStaticTexts(in: window)
      XCTAssertTrue(termTexts.contains(item.termPeek), "\(item.lang): 端末エディターの ⌥ 案内が描画される")
      XCTAssertTrue(termTexts.contains(item.termBack), "\(item.lang): 端末エディターの ⌘E 案内が描画される")
      XCTAssertFalse(termTexts.contains(item.harnessPeek))
      XCTAssertFalse(termTexts.contains(item.harnessBack))

      wc.select(1)
      if !wc.current.tabs[1].group.view.isEditorOpen { wc.toggleEditorFace() }
      let harnessTexts = try accessibilityStaticTexts(in: window)
      XCTAssertTrue(
        harnessTexts.contains(item.harnessPeek), "\(item.lang): ハーネスエディターの ⌥ 案内が描画される")
      XCTAssertTrue(
        harnessTexts.contains(item.harnessBack), "\(item.lang): ハーネスエディターの ⌘E 案内が描画される")
      XCTAssertFalse(harnessTexts.contains(item.termPeek))
      XCTAssertFalse(harnessTexts.contains(item.termBack))
    }
  }
}
