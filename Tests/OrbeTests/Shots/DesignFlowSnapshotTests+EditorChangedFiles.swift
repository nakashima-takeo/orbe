import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testEditorScmChangedFiles() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try ScmFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.warmUp()
    pumpMain(until: { scene.isReady }, "行・グラフ・HEAD の push 済みが揃う")
    let pane = scene.pane
    pumpMain(until: { Self.listIsPlaced(pane) }, "本体に既定の一覧が出る")
    try renderInPlace(
      pane, name: "editor_scm_changed_files", dir: previewDir("flows"), appearances: [true, false],
      steps: [
        (
          "sidebar_closed",
          {
            pane.toggleSidebar()
            pumpMain(until: { pane.shell.currentItem != nil }, "ボタンが出る")
          }
        ),
        ("list", { pane.shell.toggleItemList() }),
        (
          "down",
          {
            self.listKey(pane, Self.arrow(.downArrow))
            self.listKey(pane, Self.arrow(.downArrow))
          }
        ),
        (
          "enter",
          {
            self.listKey(pane, "\r")
            pumpMain(until: { Self.diffIsPlaced(pane) }, "選んだ diff が揃う")
          }
        ),
        ("list_again", { pane.shell.toggleItemList() }),
        (
          "up_all",
          {
            self.listKey(pane, Self.arrow(.upArrow))
            self.listKey(pane, Self.arrow(.upArrow))
          }
        ),
        (
          "all_changes",
          {
            self.listKey(pane, "\r")
            pumpMain(
              until: { pane.shownScmList == .allChanges && Self.listIsPlaced(pane) },
              "すべての変更一覧へ戻る")
          }
        ),
      ])
  }

  func testEditorPrChangedFiles() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.warmUp()
    pumpMain(until: { scene.isReady && scene.isDiffReady }, "PR の中身と概要の一覧が揃う")
    scene.panel.toggleViewed("README.md")
    let pane = scene.pane
    try renderInPlace(
      pane, name: "editor_pr_changed_files", dir: previewDir("flows"), appearances: [true, false],
      steps: changedFilesSteps(pane) + [
        ("list_again", { pane.shell.toggleItemList() }),
        ("up", { self.listKey(pane, Self.arrow(.upArrow)) }),
        (
          "overview",
          {
            self.listKey(pane, "\r")
            pumpMain(
              until: { pane.diff == nil && pane.shownDiffList != nil && scene.isDiffReady },
              "概要の一覧へ戻る")
          }
        ),
      ])
  }

  private func changedFilesSteps(_ pane: EditorPaneView) -> [(label: String, action: () -> Void)] {
    [
      (
        "sidebar_closed",
        {
          pane.toggleSidebar()
          pumpMain(until: { pane.shell.currentItem != nil }, "ボタンが出る")
        }
      ),
      ("list", { pane.shell.toggleItemList() }),
      ("down", { self.listKey(pane, Self.arrow(.downArrow)) }),
      (
        "enter",
        {
          self.listKey(pane, "\r")
          pumpMain(until: { Self.diffIsPlaced(pane) }, "選んだ diff が揃う")
        }
      ),
    ]
  }

  private static func diffIsPlaced(_ pane: EditorPaneView) -> Bool {
    guard let diff = pane.diff else { return false }
    if case .unavailable = diff.content { return true }
    return diff.content == .ready && diff.placement == .placed && !diff.pending
  }
}
