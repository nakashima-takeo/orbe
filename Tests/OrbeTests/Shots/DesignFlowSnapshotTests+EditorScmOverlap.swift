import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 「すべての変更」の重なり箇所 2 ステップ連結の flow（fixture は `ScmFixtures.allChangesScene`、Dark / Light 両方）。
/// 見本 `design-v4` 案 A・`stage=u15` の `Settings.swift`（ステージ済みのみ・①再編集・②元に戻す・③足して消す・未ステージ）の
/// 並列・インライン、右ペインでの 1⇄2 ステップ編集遷移、④消して戻す・複数行部分重なり（折り返し含む）・隣接分離、
/// ファイル単位の重なり（`AM`・`AD`・`DU`）、`RM`・`git add -N`・`U`・`D`、狭幅ステップ見出しを連番で撮る。
extension DesignFlowSnapshotTests {
  func testEditorScmOverlap() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try ScmFixtures.allChangesScene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.warmUp(size: NSSize(width: 1440, height: 1000))
    pumpMain(until: { scene.isAllChangesReady }, "すべての変更の 11 ファイルが揃う")
    let pane = scene.pane
    Self.settleOverlap(pane)
    try renderInPlace(
      pane, name: "editor_scm_overlap", dir: previewDir("flows"), appearances: [true, false],
      steps: overlapSettingsSteps(scene) + overlapCaseSteps(scene))
  }

  private func overlapSettingsSteps(_ scene: ScmFixtures.Scene)
    -> [(label: String, action: () -> Void)]
  {
    let pane = scene.pane
    let root = scene.panel.root
    let settings = "Sources/Demo/Settings.swift"
    return [
      ("settings_side", {}),
      (
        "settings_inline",
        { Self.resizeOverlap(pane, width: 1060, height: 1000, expectSide: false) }
      ),
      (
        "edit_to_overlap",
        {
          Self.resizeOverlap(pane, width: 1440, height: 1000, expectSide: true)
          Self.replaceLine(in: pane, root: root, path: settings, line: 3, with: "  let retries = 6")
        }
      ),
      (
        "edit_revert",
        {
          Self.replaceLine(in: pane, root: root, path: settings, line: 3, with: "  let retries = 5")
        }
      ),
    ]
  }

  private func overlapCaseSteps(_ scene: ScmFixtures.Scene)
    -> [(label: String, action: () -> Void)]
  {
    let pane = scene.pane
    let root = scene.panel.root
    let partial = "Sources/Overlap/01_RestoreAndPartial.swift"
    let am = "Sources/Overlap/02_AddedModified.swift"
    let rm = "Sources/States/03_RenamedEdited.swift"
    let settings = "Sources/Demo/Settings.swift"
    return [
      ("restore_partial_side", { Self.scrollOverlap(pane, root: root, to: partial) }),
      (
        "restore_partial_inline",
        {
          Self.resizeOverlap(pane, width: 1060, height: 1000, expectSide: false)
          Self.scrollOverlap(pane, root: root, to: partial)
        }
      ),
      (
        "file_overlaps_side",
        {
          Self.resizeOverlap(pane, width: 1440, height: 1000, expectSide: true)
          Self.scrollOverlap(pane, root: root, to: am)
        }
      ),
      (
        "file_overlaps_inline",
        {
          Self.resizeOverlap(pane, width: 1060, height: 1000, expectSide: false)
          Self.scrollOverlap(pane, root: root, to: am)
        }
      ),
      (
        "other_states_side",
        {
          Self.resizeOverlap(pane, width: 1440, height: 1000, expectSide: true)
          Self.scrollOverlap(pane, root: root, to: rm)
        }
      ),
      (
        "narrow_step_cap",
        {
          pane.toggleSidebar()
          Self.resizeOverlap(pane, width: 230, height: 700, expectSide: false)
          Self.scrollOverlap(pane, root: root, to: settings)
        }
      ),
    ]
  }

  private static func resizeOverlap(
    _ pane: EditorPaneView, width: CGFloat, height: CGFloat, expectSide: Bool
  ) {
    pane.window?.setContentSize(NSSize(width: width, height: height))
    pane.layoutSubtreeIfNeeded()
    let expected = expectSide ? 2 : 1
    pumpMain(
      until: {
        guard Self.listIsPlaced(pane), let list = pane.diffList else { return false }
        return list.prepared.values.allSatisfy {
          $0.content != .ready || $0.shownSurfaces.count == expected
        }
      }, "見せ方が揃う")
    settleOverlap(pane)
  }

  private static func scrollOverlap(_ pane: EditorPaneView, root: String, to path: String) {
    let key = EditorDiff.Key(root: root, path: path, kind: .allChanges)
    guard let list = pane.diffList, let stack = list.stack as? MetalSurfaceStack,
      let index = stack.indexByID[AnyHashable(key)]
    else { return XCTFail("区画 \(path) が無い") }
    let y = stack.geometry.top(index)
    stack.place.scroll.commit(
      ScrollBox.Commit(material: nil, remeasure: nil, limits: nil, position: SIMD2(0, y)))
    for surface in stack.mounted { surface.refreshViewport() }
    stack.refreshSections()
    settleOverlap(pane)
    // 上の区画の高さが確定して位置がずれた場合はもう一度頭へ合わせる。
    let aligned = stack.geometry.top(index)
    if abs(aligned - y) > 0.5 {
      stack.place.scroll.commit(
        ScrollBox.Commit(material: nil, remeasure: nil, limits: nil, position: SIMD2(0, aligned)))
      for surface in stack.mounted { surface.refreshViewport() }
      stack.refreshSections()
      settleOverlap(pane)
    }
  }

  private static func replaceLine(
    in pane: EditorPaneView, root: String, path: String, line: Int, with replacement: String
  ) {
    let key = EditorDiff.Key(root: root, path: path, kind: .allChanges)
    guard let diff = pane.diffList?.diff(of: key), let document = diff.document else {
      return XCTFail("\(path) の文書が無い")
    }
    let text = document.text
    let start = text.lineStart(line)
    let content = text.contentRange(ofRow: line)
    let target = NSRange(location: start + content.length - 1, length: 1)
    let surface = document.surface
    pane.window?.makeFirstResponder(surface.placeView)
    surface.selectedRange = target
    surface.placeView.keyDown(with: .key(String(replacement.suffix(1)), []))
    pumpMain(until: { diff.isCaughtUp }, "編集後の 3 層並びが追いつく")
    settleOverlap(pane)
  }

  private static func settleOverlap(_ pane: EditorPaneView) {
    pumpMain(
      until: {
        guard Self.listIsPlaced(pane), let list = pane.diffList, !list.preparingScheduled else {
          return false
        }
        let visible = list.stack.visibleSections.compactMap { $0.base as? EditorDiff.Key }
        return visible.allSatisfy { list.diff(of: $0)?.isCaughtUp == true }
      }, "見えている全区画の差分が追いつく")
    if let list = pane.diffList {
      for diff in list.prepared.values {
        diff.old?.waitUntilCaughtUp()
        diff.middle?.waitUntilCaughtUp()
        diff.newRevision?.waitUntilCaughtUp()
        diff.document?.waitUntilCaughtUp()
      }
      (list.stack as? MetalSurfaceStack)?.place.flush()
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    (pane.diffList?.stack as? MetalSurfaceStack)?.place.flush()
  }
}
