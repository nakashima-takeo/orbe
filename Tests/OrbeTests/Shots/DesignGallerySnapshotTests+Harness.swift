import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネス単一ストリーム UI の静止画スナップショット（Dark / Light ペア）。
extension DesignGallerySnapshotTests {
  func renderHarnessSnapshots(dir: URL) throws {
    let size = NSSize(width: 920, height: 680)
    try renderHarnessStreamAndStateSnapshots(size: size, dir: dir)
    try renderHarnessInteractiveAndPaletteSnapshots(size: size, dir: dir)
    try renderHarnessTurnSpineSnapshots(dir: dir)
  }

  private func renderHarnessStreamAndStateSnapshots(size: NSSize, dir: URL) throws {
    let rootModel = DesignSceneFixtures.harnessRichStreamModel()
    if let diffGroup = rootModel.displayedItems.workGroups.first(where: {
      $0.usesSingleStepDirectBody && $0.totalDiffStats != nil
    }) {
      rootModel.toggleLogExpanded(diffGroup.id)
    }
    try writePNG(
      harnessStage(rootModel), size: size, name: "harness_stream_root.png", dir: dir)
    try renderHarnessWorkGroupSnapshots(dir: dir)

    let grandchildModel = DesignSceneFixtures.harnessRichStreamModel(inspectedSessionId: "s6")
    try writePNG(
      harnessStage(grandchildModel), size: size, name: "harness_stream_grandchild.png", dir: dir)

    try writePNG(
      harnessStage(DesignSceneFixtures.harnessAdapterMissingAllModel()),
      size: size, name: "harness_state_adapter_missing_all.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessAdapterMissingKindModel(.codex)),
      size: size, name: "harness_state_adapter_missing_kind.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessConnectingModel()),
      size: size, name: "harness_state_connecting.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessSavedResumeFailedModel()),
      size: size, name: "harness_state_saved_failed.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessFatalWithSnapshotModel()),
      size: size, name: "harness_state_fatal_snapshot.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessUnavailableModel()),
      size: size, name: "harness_state_unavailable.png", dir: dir)
  }

  private func renderHarnessInteractiveAndPaletteSnapshots(size: NSSize, dir: URL) throws {
    try writeInteractiveHarnessPair(
      InteractiveHarnessShot(
        name: "harness_inquiry_question.png",
        size: size,
        focus: .dock,
        makeModel: { DesignSceneFixtures.harnessInquiryQuestionModel() }
      ),
      dir: dir)
    try writeInteractiveHarnessPair(
      InteractiveHarnessShot(
        name: "harness_inquiry_permission.png",
        size: size,
        focus: .dock,
        makeModel: { DesignSceneFixtures.harnessInquiryPermissionModel() }
      ),
      dir: dir)
    try writeInteractiveHarnessPair(
      InteractiveHarnessShot(
        name: "harness_composer_slash.png",
        size: size,
        focus: .composer,
        makeModel: { DesignSceneFixtures.harnessComposerSlashModel() },
        prepare: { $0.composer.updateDraftFromUser("/") },
        waitUntil: { $0.composer.slashCandidates.count >= 5 }
      ),
      dir: dir)

    try writeInteractiveHarnessPair(
      InteractiveHarnessShot(
        name: "harness_approval_policy_never.png",
        size: size,
        focus: .composer,
        makeModel: { DesignSceneFixtures.harnessApprovalPolicyNeverModel() }
      ),
      dir: dir)

    try writeInteractiveHarnessPair(
      InteractiveHarnessShot(
        name: "harness_approval_policy_next_turn.png",
        size: size,
        focus: .composer,
        makeModel: { DesignSceneFixtures.harnessApprovalPolicyNextTurnDowngradeModel() }
      ),
      dir: dir)

    try renderHarnessLiveSnapshots(size: size, dir: dir)
    try renderHarnessPaletteSnapshots(dir: dir)
  }

  private func renderHarnessLiveSnapshots(size: NSSize, dir: URL) throws {
    try writeInteractiveHarnessPair(
      InteractiveHarnessShot(
        name: "harness_live_running.png",
        size: size,
        focus: .composer,
        makeModel: { DesignSceneFixtures.harnessLiveRunningModel() },
        prepare: { _ = $0.composer.handleInterruptEscape() }
      ),
      dir: dir)
    try writeInteractiveHarnessPair(
      InteractiveHarnessShot(
        name: "harness_live_waiting_children.png",
        size: size,
        focus: .composer,
        makeModel: { DesignSceneFixtures.harnessLiveWaitingChildrenModel() }
      ),
      dir: dir)
    try writeInteractiveHarnessPair(
      InteractiveHarnessShot(
        name: "harness_inquiry_permission_expanded.png",
        size: size,
        focus: .composer,
        makeModel: { DesignSceneFixtures.harnessInquiryPermissionExpandedModel() }
      ),
      dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessBreadcrumbStatesModel()),
      size: size, name: "harness_breadcrumb_states.png", dir: dir)
  }

  private func renderHarnessPaletteSnapshots(dir: URL) throws {
    let paletteSize = NSSize(width: 680, height: 520)
    let modelPalette = DesignSceneFixtures.harnessModelPaletteModel(withError: true)
    try writePNG(
      harnessPaletteStage(modelPalette.render, canvas: paletteSize),
      size: paletteSize, name: "harness_palette_model.png", dir: dir)

    let approvalPalette = DesignSceneFixtures.harnessApprovalPolicyPaletteModel(
      currentPolicy: .auto, withError: false)
    try writePNG(
      harnessPaletteStage(approvalPalette.render, canvas: paletteSize),
      size: paletteSize, name: "harness_palette_approval_policy.png", dir: dir)

    let approvalNextTurnPalette = DesignSceneFixtures.harnessApprovalPolicyPaletteModel(
      kind: .codex, currentPolicy: .never, withError: false,
      hasRunningNextTurnApprovalSession: true)
    try writePNG(
      harnessPaletteStage(approvalNextTurnPalette.render, canvas: paletteSize),
      size: paletteSize, name: "harness_palette_approval_policy_next_turn.png", dir: dir)

    let sessionsPalette = DesignSceneFixtures.harnessSessionsPaletteModel(activeSessionId: "s6")
    try writePNG(
      harnessPaletteStage(sessionsPalette.render, canvas: paletteSize),
      size: paletteSize, name: "harness_palette_sessions.png", dir: dir)
  }

  private struct InteractiveHarnessShot {
    let name: String
    let size: NSSize
    let focus: HarnessFocusCoordinator.ActiveFocus
    let makeModel: () -> HarnessStreamModel
    var prepare: (HarnessStreamModel) -> Void = { _ in }
    var waitUntil: ((HarnessStreamModel) -> Bool)?
  }

  /// 各外観ごとに独立したモデルと実窓を作成し、本番と同じ実 `firstResponder` と非同期スキル読込で撮影する。
  private func writeInteractiveHarnessPair(_ shot: InteractiveHarnessShot, dir: URL) throws {
    let base = (shot.name as NSString).deletingPathExtension
    for dark in [true, false] {
      let model = shot.makeModel()
      let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      let host = NSHostingView(
        rootView: harnessStage(model)
          .frame(width: shot.size.width, height: shot.size.height))
      host.frame = NSRect(origin: .zero, size: shot.size)
      host.appearance = appearance
      let window = OrbeWindowFake(
        contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
      window.appearance = appearance
      window.contentView = host
      window.onFirstResponderChange = { [weak model] responder in
        MainActor.assumeIsolated { model?.syncFirstResponder(responder) }
      }
      defer {
        window.onFirstResponderChange = nil
        window.contentView = nil
        model.cancelBackgroundWork()
      }
      mountAndFocusInteractiveHarness(shot: shot, model: model, host: host, window: window)
      let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: rep)
      let url = dir.appendingPathComponent(dark ? shot.name : "\(base)_light.png")
      try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
      print("[gallery] wrote \(url.path)")
    }
  }

  private func mountAndFocusInteractiveHarness(
    shot: InteractiveHarnessShot,
    model: HarnessStreamModel,
    host: NSView,
    window: OrbeWindowFake
  ) {
    let deadline = Date().addingTimeInterval(2.0)
    while Date() < deadline {
      host.layoutSubtreeIfNeeded()
      let target: NSView? =
        shot.focus == .dock
        ? model.focusCoordinator.dockFocusView
        : model.focusCoordinator.composerTextView
      if let target, target.window === window {
        window.makeFirstResponder(target)
        break
      }
      RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    shot.prepare(model)
    let readyDeadline = Date().addingTimeInterval(2.0)
    while Date() < readyDeadline {
      host.layoutSubtreeIfNeeded()
      if model.focusCoordinator.activeFocus == shot.focus, shot.waitUntil?(model) ?? true {
        break
      }
      RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    host.layoutSubtreeIfNeeded()
  }

  /// 作業まとめ行の既定折りたたみ一覧と、第 1 段（ステップ一覧）・第 2 段（diff・出力・思考全文）の展開。
  private func renderHarnessWorkGroupSnapshots(dir: URL) throws {
    let size = NSSize(width: 920, height: 900)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessWorkGroupModel()),
      size: size, name: "harness_work_group_folded.png", dir: dir)

    let expanded = DesignSceneFixtures.harnessWorkGroupModel()
    if let group = expanded.displayedItems.workGroups.first {
      expanded.toggleLogExpanded(group.id)
      for step in group.steps where step.category == .edit || step.category == .thought {
        expanded.toggleLogExpanded(step.id)
      }
    }
    try writePNG(
      harnessStage(expanded), size: size, name: "harness_work_group_expanded.png", dir: dir)
  }

  private func harnessStage(_ model: HarnessStreamModel) -> some View {
    HarnessTabScreenView(model: model)
      .environment(\.chromeTranslucency, ChromeTranslucency())
      .environment(\.localization, LocalizationStore(language: .ja))
      .environment(\.chromeFontResolver, ChromeFontResolver())
  }

  private func harnessPaletteStage(_ palette: PaletteModel, canvas: NSSize) -> some View {
    paletteOverlaySnapshot(palette, canvas: canvas)
      .environment(\.chromeTranslucency, ChromeTranslucency())
      .environment(\.localization, LocalizationStore(language: .ja))
      .environment(\.chromeFontResolver, ChromeFontResolver())
  }
}
