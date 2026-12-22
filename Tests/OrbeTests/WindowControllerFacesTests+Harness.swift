import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// エディター面が直下のタブ種別（端末／ハーネス）に追従する契約を守る。
///
/// 壊れると何が起きるか。ハーネスタブの上のエディターが端末向けの文言（「端末を表示」「ターミナルへ戻る」）を
/// 出し、⌥ と ⌘E の行き先を取り違えて案内する。
@MainActor
extension WindowControllerFacesTests {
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
