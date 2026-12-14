import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// Changes のガターと見出しによるステージ操作の flow（fixture は `ScmFixtures.sectionsScene`、Dark / Light 両方）。
/// 並列 3 状態（全ステージ済み・一部ステージ済み進捗リング・未ステージ）→ 左右分割リサイズ → ガターの `✓` ホバー（`−` 切替）→
/// 並列未ステージ行選択バナー → 並列ステージ済み行選択バナー → 1080px インライン未ステージ行選択バナー →
/// 部分破棄確認ダイアログ（通常ファイル／未追跡全行のゴミ箱移動）→ ハンク部分ステージ実行後の即時反映を連番で撮る。
extension DesignFlowSnapshotTests {
  func testEditorScmStage() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try ScmFixtures.sectionsScene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.warmUp(size: NSSize(width: 1440, height: 1000))
    pumpMain(until: { scene.isSectionsReady }, "区分の中身が揃う")
    let pane = scene.pane
    Self.settleStageFlow(pane)
    try shootStageFlow(
      pane, name: "editor_scm_stage", dir: previewDir("flows"), appearances: [true, false],
      steps: stageLayoutAndHoverSteps(scene) + stageSelectionSteps(scene) + stageActionSteps(scene))
  }

  private struct StageStep {
    let label: String
    let action: () -> Void
    let beforeCapture: (() -> Void)?

    init(_ label: String, action: @escaping () -> Void, beforeCapture: (() -> Void)? = nil) {
      self.label = label
      self.action = action
      self.beforeCapture = beforeCapture
    }
  }

  private func shootStageFlow(
    _ pane: EditorPaneView, name: String, dir: URL, appearances: [Bool], steps: [StageStep]
  ) throws {
    for (idx, step) in steps.enumerated() {
      step.action()
      for dark in appearances {
        pane.window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        pane.layoutSubtreeIfNeeded()
        step.beforeCapture?()
        let rep = try XCTUnwrap(pane.bitmapImageRepForCachingDisplay(in: pane.bounds))
        pane.cacheDisplay(in: pane.bounds, to: rep)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let url = dir.appendingPathComponent(
          String(format: "%@_%02d_%@%@.png", name, idx, step.label, dark ? "" : "_light"))
        try data.write(to: url)
        print("[shot] wrote \(url.path)")
      }
    }
  }

  private static let stageAppShell = "Sources/Orbe/App/Layout/AppShell.swift"
  private static let stageStream = "Sources/Orbe/Features/Editor/ChangesStream.swift"
  private static let stageBar = "Sources/Orbe/Features/Editor/EditorBar.swift"

  private func stageLayoutAndHoverSteps(_ scene: ScmFixtures.Scene) -> [StageStep] {
    let pane = scene.pane
    let root = scene.panel.root
    return [
      StageStep("all_changes_side", action: {}),
      StageStep(
        "split_resize",
        action: {
          pane.moveDiffDivider(toLeft: pane.bodyRect.width * 0.38)
          Self.settleStageFlow(pane)
        }),
      StageStep(
        "hover_staged_button",
        action: {
          pane.evenDiffSides()
          Self.settleStageFlow(pane)
        },
        beforeCapture: {
          Self.hoverGutterButton(
            in: pane, root: root, path: Self.stageStream, line: 2, trailing: true)
        }),
    ]
  }

  private func stageSelectionSteps(_ scene: ScmFixtures.Scene) -> [StageStep] {
    let pane = scene.pane
    let root = scene.panel.root
    return [
      StageStep(
        "select_unstaged_side",
        action: {
          Self.clearStackHover(in: pane)
          let key = EditorDiff.Key(root: root, path: Self.stageStream, kind: .allChanges)
          guard let diff = pane.diffList?.diff(of: key), let surface = diff.newSurface else {
            return XCTFail("ChangesStream の面が無い")
          }
          diff.surface(
            surface,
            didSelectNumbers: .toggle(.document(7), group: DiffStageBucket.unstaged.rawValue))
          Self.settleStageFlow(pane)
        }),
      StageStep(
        "select_staged_side",
        action: {
          let key = EditorDiff.Key(root: root, path: Self.stageAppShell, kind: .allChanges)
          guard let diff = pane.diffList?.diff(of: key), let surface = diff.newSurface else {
            return XCTFail("AppShell の面が無い")
          }
          diff.surface(
            surface,
            didSelectNumbers: .toggle(.document(4), group: DiffStageBucket.staged.rawValue))
          diff.surface(
            surface,
            didSelectNumbers: .extend(to: .document(5), group: DiffStageBucket.staged.rawValue))
          Self.settleStageFlow(pane)
        }),
      StageStep(
        "select_unstaged_inline",
        action: {
          pane.window?.setContentSize(NSSize(width: 1080, height: 1000))
          pane.layoutSubtreeIfNeeded()
          pumpMain(
            until: {
              guard Self.listIsPlaced(pane), let list = pane.diffList else { return false }
              return list.prepared.values.allSatisfy {
                $0.content != .ready || $0.shownSurfaces.count == 1
              }
            }, "1080 インラインに揃う")
          let key = EditorDiff.Key(root: root, path: Self.stageStream, kind: .allChanges)
          guard let diff = pane.diffList?.diff(of: key), let surface = diff.newSurface else {
            return XCTFail("ChangesStream のインライン面が無い")
          }
          diff.surface(
            surface,
            didSelectNumbers: .toggle(.document(7), group: DiffStageBucket.unstaged.rawValue))
          Self.settleStageFlow(pane)
        }),
    ]
  }

  private func stageActionSteps(_ scene: ScmFixtures.Scene) -> [StageStep] {
    let pane = scene.pane
    let panel = scene.panel
    let root = panel.root
    return [
      StageStep(
        "discard_confirm",
        action: {
          pane.diffList?.clearLineSelection()
          pane.window?.setContentSize(NSSize(width: 1440, height: 1000))
          pane.layoutSubtreeIfNeeded()
          pumpMain(
            until: {
              guard Self.listIsPlaced(pane), let list = pane.diffList else { return false }
              return list.prepared.values.allSatisfy {
                $0.content != .ready || $0.shownSurfaces.count == 2
              }
            }, "1440 並列に戻る")
          Self.settleStageFlow(pane)
          Self.pressGutterAction(in: pane, root: root, path: Self.stageStream, operation: .discard)
          pumpMain(until: { pane.confirm.isShown }, "部分破棄の確認が出る")
        }),
      StageStep(
        "discard_trash_confirm",
        action: {
          pane.confirm.close(.owner)
          Self.pressGutterAction(in: pane, root: root, path: Self.stageBar, operation: .discard)
          pumpMain(until: { pane.confirm.isShown }, "未追跡ゴミ箱破棄の確認が出る")
        }),
      StageStep(
        "after_partial_stage",
        action: {
          pane.confirm.close(.owner)
          Self.pressGutterAction(in: pane, root: root, path: Self.stageStream, operation: .stage)
          pumpMain(
            until: {
              panel.control.operations.isEmpty
                && !panel.changes.changes.contains(where: { $0.path == Self.stageStream })
            }, "ChangesStream の未ステージハンクを部分ステージ")
          Self.settleStageFlow(pane)
        }),
    ]
  }

  private static func hoverGutterButton(
    in pane: EditorPaneView, root: String, path: String, line: Int, trailing: Bool
  ) {
    let key = EditorDiff.Key(root: root, path: path, kind: .allChanges)
    guard let list = pane.diffList, let stack = list.stack as? MetalSurfaceStack,
      let sectionIndex = stack.indexByID[AnyHashable(key)],
      let diff = list.diff(of: key), let leftSurface = diff.oldSurface as? MetalTextSurface
    else { return XCTFail("\(path) の並列ガター座標を取れない") }
    let x = stack.split.left + (trailing ? 38 : 14)
    let y =
      stack.geometry.top(sectionIndex) + Theme.Layout.editorDiffHeader
      + CGFloat(leftSurface.rows.y(ofLine: line)) + leftSurface.config.lineHeight * 0.5
      - stack.verticalPosition
    _ = stack.hover(at: CGPoint(x: x, y: y))
    XCTAssertNotNil(leftSurface.gutterButtonHover, "ホバーが \(path) のガターボタンに当たる")
    stack.place.flush()
  }

  private static func clearStackHover(in pane: EditorPaneView) {
    guard let stack = pane.diffList?.stack as? MetalSurfaceStack else { return }
    _ = stack.hover(at: nil)
    stack.place.flush()
  }

  private static func pressGutterAction(
    in pane: EditorPaneView, root: String, path: String, operation: DiffStageAction.Operation
  ) {
    let key = EditorDiff.Key(root: root, path: path, kind: .allChanges)
    guard let diff = pane.diffList?.diff(of: key), let surface = diff.newSurface,
      let index = diff.gutterActions.firstIndex(where: { $0.operation == operation })
    else { return XCTFail("\(path) の \(operation) ガターボタンが無い") }
    diff.surface(surface, didPressGutterButton: index)
  }

  private static func settleStageFlow(_ pane: EditorPaneView) {
    pumpMain(
      until: {
        guard Self.listIsPlaced(pane), let list = pane.diffList, !list.preparingScheduled else {
          return false
        }
        let visible = list.stack.visibleSections.compactMap { $0.base as? EditorDiff.Key }
        return visible.allSatisfy { list.diff(of: $0)?.isCaughtUp == true }
      }, "全区画の差分が揃う")
    if let list = pane.diffList {
      for diff in list.prepared.values {
        diff.old?.waitUntilCaughtUp()
        diff.middle?.waitUntilCaughtUp()
        diff.newRevision?.waitUntilCaughtUp()
        diff.document?.waitUntilCaughtUp()
      }
      (list.stack as? MetalSurfaceStack)?.place.flush()
    }
    pane.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    (pane.diffList?.stack as? MetalSurfaceStack)?.place.flush()
  }
}
