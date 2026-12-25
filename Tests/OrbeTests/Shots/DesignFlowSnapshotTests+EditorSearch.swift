import OrbeEditorCore
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testEditorSearch() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try EditorShellFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.warmUp()
    pumpMain(until: { scene.isReady }, "git バッジが揃う")
    let pane = scene.pane
    let search = pane.projectSearch
    var closeMenu: () -> Void = {}
    try flow(
      "editor_search", size: NSSize(width: 1100, height: 640), render: { scene.view },
      appearances: [true, false],
      steps: [
        ("command_shift_f", { pane.showProjectSearch(seed: pane.projectSearchSeed()) }),
        (
          "typed",
          {
            search.setPattern("activeDocument")
            pumpMain(until: { search.phase == .done }, "打鍵から 300ms 後の検索が終わる")
          }
        ),
        ("results_focused", { search.focusResults() }),
        ("down", { search.moveSelection(by: 1, isRepeat: false) }),
        ("menu", { closeMenu = self.openMenu(pane.searchResults.list, row: 2) }),
        (
          "escape_to_explorer",
          {
            closeMenu()
            pane.searchResults.list.keyDown(with: .key("\u{1b}", []))
          }
        ),
        ("command_shift_f_again", { pane.showProjectSearch(seed: pane.projectSearchSeed()) }),
        ("back_to_tree", { search.dismiss() }),
        (
          "f4_next",
          {
            pane.window?.makeFirstResponder(pane.focusTarget)
            let f4 = String(UnicodeScalar(NSEvent.SpecialKey.f4.rawValue)!)
            XCTAssertTrue(pane.handleStepKey(.key(f4, [])))
          }
        ),
      ])
  }
}
