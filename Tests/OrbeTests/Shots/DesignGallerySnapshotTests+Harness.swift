import AppKit
import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {
  func renderHarnessSnapshots(dir: URL) throws {
    let size = NSSize(width: 920, height: 680)
    try renderHarnessStreamAndStateSnapshots(size: size, dir: dir)
    try renderHarnessMarkdownSnapshots(dir: dir)
    try renderHarnessInteractiveAndPaletteSnapshots(size: size, dir: dir)
    try renderHarnessTurnSpineSnapshots(dir: dir)
    try renderHarnessTextZoomSnapshots(dir: dir)
    try renderHarnessSearchSnapshots(size: size, dir: dir)
  }

  private func renderHarnessMarkdownSnapshots(dir: URL) throws {
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessMarkdownConversationModel()),
      size: NSSize(width: 920, height: 1_040),
      name: "harness_markdown_conversation.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessMarkdownHeadingsAndCodeModel()),
      size: NSSize(width: 920, height: 1_320),
      name: "harness_markdown_headings_code.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessMarkdownTablesListsQuotesModel()),
      size: NSSize(width: 920, height: 1_800),
      name: "harness_markdown_tables_lists_quotes.png", dir: dir)
  }

  private func renderHarnessStreamAndStateSnapshots(size: NSSize, dir: URL) throws {
    try writePNG(
      harnessStage(try harnessStreamModelWithExpandedDiff()), size: size,
      name: "harness_stream_root.png", dir: dir)
    try renderHarnessWorkGroupSnapshots(dir: dir)

    let grandchildModel = DesignSceneFixtures.harnessRichStreamModel(inspectedSessionId: "s6")
    try writePNG(
      harnessStage(grandchildModel), size: size, name: "harness_stream_grandchild.png", dir: dir)

    try renderHarnessDraftSnapshots(size: size, dir: dir)
    try renderHarnessTrustSnapshots(size: size, dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessSavedResumeFailedModel()),
      size: size, name: "harness_state_saved_failed.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessSavedFolderMissingModel()),
      size: size, name: "harness_state_saved_folder_missing.png", dir: dir)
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
    let permissionModels: [(name: String, makeModel: () -> HarnessStreamModel)] = [
      ("command", { DesignSceneFixtures.harnessCommandPermissionModel() }),
      (
        "command_note",
        { DesignSceneFixtures.harnessCommandPermissionModel(note: "ストリームのテストを実行する") }
      ),
      ("large_diff", { DesignSceneFixtures.harnessLargeDiffPermissionModel() }),
    ]
    for (name, makeModel) in permissionModels {
      try writeInteractiveHarnessPair(
        InteractiveHarnessShot(
          name: "harness_inquiry_permission_\(name).png", size: size, focus: .dock,
          makeModel: makeModel),
        dir: dir)
    }
    try renderHarnessSlashSnapshots(size: size, dir: dir)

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
    try renderHarnessRewindSnapshots(size: size, dir: dir)
    try renderHarnessPopoverSnapshots(dir: dir)
  }

  private func renderHarnessLiveSnapshots(size: NSSize, dir: URL) throws {
    try writeInteractiveHarnessPair(
      InteractiveHarnessShot(
        name: "harness_live_running.png",
        size: size,
        focus: .composer,
        makeModel: { DesignSceneFixtures.harnessLiveRunningModel() },
        prepare: { _ = $0.composer.handleEscape(for: .interrupt) }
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
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessBreadcrumbDuplicateModel()),
      size: size, name: "harness_breadcrumb_duplicate.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessBreadcrumbDuplicateModel(longAgents: true)),
      size: NSSize(width: 470, height: 680), name: "harness_breadcrumb_duplicate_narrow.png",
      dir: dir)
  }

  struct InteractiveHarnessShot {
    let name: String
    let size: NSSize
    let focus: HarnessFocusCoordinator.ActiveFocus
    let makeModel: () -> HarnessStreamModel
    var prepare: (HarnessStreamModel) -> Void = { _ in }
    var waitUntil: ((HarnessStreamModel) -> Bool)?
    var language = Language.ja
  }

  func writeInteractiveHarnessPair(_ shot: InteractiveHarnessShot, dir: URL) throws {
    let base = (shot.name as NSString).deletingPathExtension
    for dark in [true, false] {
      let model = shot.makeModel()
      let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      let host = NSHostingView(
        rootView: harnessStage(model, language: shot.language)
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
      let data = try XCTUnwrap(capturePNG(host))
      let url = dir.appendingPathComponent(dark ? shot.name : "\(base)_light.png")
      try data.write(to: url)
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
        switch shot.focus {
        case .dock: model.focusCoordinator.dockFocusView
        case .search: model.focusCoordinator.searchTextView
        default: model.focusCoordinator.composerTextView
        }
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
    if let delegated = expanded.displayedItems.workGroups.first(where: {
      !$0.delegatedAgents.isEmpty
    }) {
      expanded.toggleLogExpanded(delegated.id)
    }
    try writePNG(
      harnessStage(expanded), size: size, name: "harness_work_group_expanded.png", dir: dir)
    try writePNG(
      harnessStage(DesignSceneFixtures.harnessOpenFileModel()),
      size: size, name: "harness_open_file_logs.png", dir: dir)
  }

  private func harnessStreamModelWithExpandedDiff() throws -> HarnessStreamModel {
    let model = DesignSceneFixtures.harnessRichStreamModel()
    let diffGroup = try XCTUnwrap(
      model.displayedItems.workGroups.first { $0.totalDiffStats != nil },
      "展開対象の diff 作業グループが存在する")
    let diffStepId = try XCTUnwrap(
      diffGroup.steps.first { $0.log.diffStats != nil }?.id,
      "diff 作業グループ内に展開対象ステップが存在する")
    model.toggleLogExpanded(diffGroup.id)
    if !diffGroup.usesSingleStepDirectBody {
      model.toggleLogExpanded(diffStepId)
    }
    return model
  }

  private func renderHarnessTextZoomSnapshots(dir: URL) throws {
    for percent in [80, 120, 140] {
      func write(_ model: HarnessStreamModel, height: CGFloat, name: String) throws {
        try writePNG(
          harnessStage(model, textZoomPercent: percent), size: NSSize(width: 920, height: height),
          name: "harness_text_zoom_\(name)_\(percent).png", dir: dir)
      }
      try write(
        DesignSceneFixtures.harnessMarkdownHeadingsAndCodeModel(), height: 1_850,
        name: "headings_code")
      try write(
        DesignSceneFixtures.harnessMarkdownTablesListsQuotesModel(), height: 2_520,
        name: "tables_lists")
      try write(try harnessStreamModelWithExpandedDiff(), height: 1_040, name: "stream")
      try write(
        DesignSceneFixtures.harnessInquiryPermissionModel(), height: 1_040, name: "permission")
    }
  }

  func harnessStage(
    _ model: HarnessStreamModel, textZoomPercent: Int = 100, language: Language = .ja
  ) -> some View {
    HarnessTabScreenView(model: model)
      .environment(\.harnessTextZoom, HarnessTextZoom(percent: textZoomPercent))
      .environment(\.chromeTranslucency, ChromeTranslucency())
      .environment(\.localization, LocalizationStore(language: language))
      .environment(\.chromeFontResolver, ChromeFontResolver())
  }
}
