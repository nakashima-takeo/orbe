import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
extension WindowControllerFacesTests {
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
    defer { wc.session.finalizeHarnessForTermination() }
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

      wc.session.select(1)
      if !wc.faces(of: wc.current.tabs[1].group).view.isEditorOpen { wc.toggleEditorFace() }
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
