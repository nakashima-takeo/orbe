import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testHarnessStreamLogs() throws {
    let model = DesignSceneFixtures.harnessRichStreamModel()
    let diffGroup = try XCTUnwrap(
      model.displayedItems.workGroups.first { $0.totalDiffStats != nil })
    let diffStepId = diffGroup.steps.first { $0.log.diffStats != nil }?.id
    try flow(
      "harness_stream_logs", size: NSSize(width: 920, height: 680),
      render: { harnessFlowStage(model) },
      steps: [
        ("collapsed", {}),
        (
          "diff_open",
          {
            model.toggleLogExpanded(diffGroup.id)
            if !diffGroup.usesSingleStepDirectBody, let diffStepId {
              model.toggleLogExpanded(diffStepId)
            }
          }
        ),
        ("expand_all", { model.toggleExpandAllLogs() }),
        ("collapse_all", { model.toggleExpandAllLogs() }),
      ])
  }

  func testHarnessSessionNavigation() throws {
    let model = DesignSceneFixtures.harnessRichStreamModel()
    try flow(
      "harness_session_navigation", size: NSSize(width: 920, height: 680),
      render: { harnessFlowStage(model) },
      steps: [
        ("root_s1", {}),
        ("child_s2", { model.inspectSession("s2") }),
        ("grandchild_s6", { model.inspectSession("s6") }),
        ("cycle_next", { model.cycleSession(.next) }),
        ("return_root", { model.inspectSession(nil) }),
      ])
  }

  func testHarnessTurnJump() throws {
    let size = NSSize(width: 920, height: 520)
    let model = DesignSceneFixtures.harnessMultiTurnModel()
    let appearance = NSAppearance(named: .darkAqua)
    let host = NSHostingView(
      rootView: harnessFlowStage(model).frame(width: size.width, height: size.height))
    host.frame = NSRect(origin: .zero, size: size)
    host.appearance = appearance
    let window = NSWindow(
      contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = appearance
    window.contentView = host
    _ = holdUntilTestEnds(window)

    let dir = previewDir("flows")
    let steps: [(String, () -> Void)] = [
      ("initial", {}),
      ("jump_next_t2", { model.jumpTurn(.next) }),
      ("jump_next_t3", { model.jumpTurn(.next) }),
      ("jump_next_t4", { model.jumpTurn(.next) }),
      ("jump_next_clamp", { model.jumpTurn(.next) }),
      ("jump_prev_t3", { model.jumpTurn(.previous) }),
    ]
    for (idx, (label, action)) in steps.enumerated() {
      action()
      host.layoutSubtreeIfNeeded()
      RunLoop.current.run(until: Date().addingTimeInterval(0.3))
      let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: rep)
      let url = dir.appendingPathComponent(
        String(format: "harness_turn_jump_%02d_%@.png", idx, label))
      try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
      print("[flow] wrote \(url.path)")
    }
  }

  func testHarnessInquiryFlow() throws {
    let model = DesignSceneFixtures.makeLiveStreamModel(
      inquiries: DesignSceneFixtures.harnessSampleInquiries(),
      hasRunningTurn: true
    )
    var clock: TimeInterval = 1_000
    model.inquiryDock.confirmGuard.monotonicNow = { clock }
    try runInteractiveHarnessFlow(
      name: "harness_inquiry_flow",
      model: model,
      focus: .dock,
      size: NSSize(width: 920, height: 680),
      steps: [
        InteractiveFlowStep(label: "initial_selected", action: {}),
        InteractiveFlowStep(
          label: "question_2_multi",
          action: {
            clock += 1.0
            model.inquiryDock.handleDockKey(.confirm, isRepeat: false)
          }),
        InteractiveFlowStep(
          label: "multi_toggled",
          action: {
            model.inquiryDock.handleDockKey(.space, isRepeat: false)
            model.inquiryDock.handleDockKey(.digit(1), isRepeat: false)
          }),
        InteractiveFlowStep(
          label: "permission_dock",
          action: {
            model.inquiryDock.cycleInquiry(delta: 1)
            model.inquiryDock.handleDockKey(.right, isRepeat: false)
          }),
        InteractiveFlowStep(
          label: "permission_json",
          action: {
            model.inquiryDock.togglePermissionRawInput()
          }),
      ]
    )
  }

  func testHarnessComposerFlow() throws {
    let model = DesignSceneFixtures.makeLiveStreamModel(
      inquiries: [],
      hasRunningTurn: true,
      actions: HarnessStreamActions(loadTrustedSkills: { _ in
        DesignSceneFixtures.harnessSampleSlashSkills()
      })
    )
    try runInteractiveHarnessFlow(
      name: "harness_composer_flow",
      model: model,
      focus: .composer,
      size: NSSize(width: 920, height: 680),
      steps: [
        InteractiveFlowStep(
          label: "idle_draft",
          action: { model.composer.updateDraftFromUser("テスト結果を確認してください") }),
        InteractiveFlowStep(
          label: "slash_open",
          action: { model.composer.updateDraftFromUser("/") },
          ready: { model.composer.slashCandidates.count >= 5 }),
        InteractiveFlowStep(
          label: "slash_filtered",
          action: { model.composer.updateDraftFromUser("/pl") }),
        InteractiveFlowStep(
          label: "slash_expanded",
          action: { model.composer.completeSlashSelection(via: .tab) }),
        InteractiveFlowStep(
          label: "interrupt_armed",
          action: {
            model.composer.updateDraftFromUser("")
            _ = model.composer.handleInterruptEscape()
          }),
      ]
    )
  }

  struct InteractiveFlowStep {
    let label: String
    let action: () -> Void
    var ready: (() -> Bool)?
  }

  struct InteractiveFlowTarget {
    let name: String
    let model: HarnessStreamModel
    let focus: HarnessFocusCoordinator.ActiveFocus
    let size: NSSize
    var dark = true
  }

  func runInteractiveHarnessFlow(
    name: String,
    model: HarnessStreamModel,
    focus: HarnessFocusCoordinator.ActiveFocus,
    size: NSSize,
    steps: [InteractiveFlowStep]
  ) throws {
    try runInteractiveHarnessFlow(
      InteractiveFlowTarget(name: name, model: model, focus: focus, size: size),
      root: harnessFlowStage(model), steps: steps)
  }

  func runInteractiveHarnessFlow<Root: View>(
    _ target: InteractiveFlowTarget, root: Root, steps: [InteractiveFlowStep]
  ) throws {
    let (name, model, focus, size, dark) = (
      target.name, target.model, target.focus, target.size, target.dark
    )
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let host = NSHostingView(rootView: root.frame(width: size.width, height: size.height))
    host.frame = NSRect(origin: .zero, size: size)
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
    let mountDeadline = Date().addingTimeInterval(2.0)
    while Date() < mountDeadline {
      host.layoutSubtreeIfNeeded()
      let target: NSView? =
        focus == .dock
        ? model.focusCoordinator.dockFocusView
        : model.focusCoordinator.composerTextView
      if let target, target.window === window {
        window.makeFirstResponder(target)
        break
      }
      RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    let dir = previewDir("flows")
    for (idx, step) in steps.enumerated() {
      step.action()
      let stepDeadline = Date().addingTimeInterval(2.0)
      while Date() < stepDeadline {
        host.layoutSubtreeIfNeeded()
        if step.ready?() ?? true { break }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
      }
      RunLoop.current.run(until: Date().addingTimeInterval(0.05))
      host.layoutSubtreeIfNeeded()
      let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: rep)
      let url = dir.appendingPathComponent(
        String(format: "%@_%02d_%@%@.png", name, idx, step.label, dark ? "" : "_light"))
      try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
      print("[flow] wrote \(url.path)")
    }
  }

  func testHarnessPalettesFlow() throws {
    let size = NSSize(width: 920, height: 680)
    let store = DesignSceneFixtures.harnessPreviewUsageStore()
    let stream = DesignSceneFixtures.harnessUsageStreamModel(usageStore: store)
    let modelPalette = DesignSceneFixtures.harnessModelPopoverModel(usageStore: store)
    let sessionsPalette = HarnessSessionsPaletteModel(
      workspaceId: UUID(), tabId: 1,
      snapshot: .init(sessions: stream.sessions, inquiries: [], activeSessionId: "s1"))
    let anchor = HarnessPopoverShotAnchor(stream: stream, kind: .model)
    try flow(
      "harness_palettes_flow", size: size,
      render: {
        HarnessPopoverShotStage(stream: stream, anchor: anchor) { maxHeight in
          if anchor.kind == .sessions {
            HarnessSessionsPopoverCard(model: sessionsPalette, maxHeight: maxHeight)
          } else {
            HarnessModelPopoverCard(model: modelPalette, maxHeight: maxHeight)
          }
        }
      },
      until: { anchor.isShown }, appearances: [true, false],
      steps: [
        ("model_open", {}),
        ("model_filter", { modelPalette.query = "sonnet" }),
        ("model_scoped_custom", { modelPalette.query = "agy gemini-3-pro" }),
        (
          "model_error",
          {
            modelPalette.query = ""
            modelPalette.applyExternalResult(.rejected("親 CLI を切り替えられませんでした。"))
          }
        ),
        ("sessions_open", { anchor.kind = .sessions }),
        (
          "sessions_move",
          { sessionsPalette.move(1) }
        ),
      ])
  }

  func testHarnessApprovalPolicyPaletteFlow() throws {
    let size = NSSize(width: 920, height: 680)
    let stream = DesignSceneFixtures.harnessUsageStreamModel()
    let stub = HarnessApprovalPolicyTargetStub(currentPolicy: .auto)
    let palette = stub.makePalette()
    let anchor = HarnessPopoverShotAnchor(stream: stream, kind: .approvalPolicy)
    try flow(
      "harness_approval_policy_palette_flow", size: size,
      render: {
        HarnessPopoverShotStage(stream: stream, anchor: anchor) {
          HarnessApprovalPolicyPopoverCard(model: palette, maxHeight: $0)
        }
      },
      until: { anchor.isShown }, appearances: [true, false],
      steps: [
        ("open_auto", {}),
        ("select_never", { palette.move(1) }),
        (
          "next_turn_notice",
          {
            stub.state = HarnessApprovalPolicyTargetState(
              kind: .codex, currentPolicy: .auto, blocker: nil,
              hasRunningNextTurnApprovalSession: true)
            palette.sync()
          }
        ),
        (
          "rejected_error",
          {
            stub.results = [
              .rejected("親セッション（codex）は承認ポリシー「Allow all」に対応するモードを備えていません。")
            ]
            palette.activate()
            pumpMain(until: { palette.lastError != nil })
          }
        ),
        (
          "blocked_switching",
          {
            stub.setBlocker(.switching)
            palette.sync()
          }
        ),
      ])
  }

  func testHarnessApprovalPolicyDockFlow() throws {
    let model = DesignSceneFixtures.makeLiveStreamModel(
      inquiries: [DesignSceneFixtures.harnessSamplePermissionInquiry()],
      hasRunningTurn: true,
      approvalPolicy: .ask
    )
    try runInteractiveHarnessFlow(
      name: "harness_approval_policy_dock_flow",
      model: model,
      focus: .dock,
      size: NSSize(width: 920, height: 680),
      steps: [
        InteractiveFlowStep(label: "permission_ask", action: {}),
        InteractiveFlowStep(
          label: "elevating",
          action: {
            model.configurePreviewInteraction(
              isLive: true, hasRunningTurn: true,
              approvalPolicy: .ask, isApprovalPolicySwitching: true)
          }),
        InteractiveFlowStep(
          label: "elevated_never",
          action: {
            model.previewSource = HarnessStreamModel.PreviewSource(
              screenMode: .stream(banner: nil),
              cwd: "/Users/demo/github/orbe",
              sessions: model.sessions,
              entriesBySession: DesignSceneFixtures.harnessApprovalPolicyNeverModel()
                .previewSource?.entriesBySession ?? [:],
              pendingBySession: [:],
              activeGroupsByParent: [:],
              inquiries: [],
              waitsBySession: [:],
              isLiveOverride: true,
              hasRunningTurn: false,
              approvalPolicy: .never
            )
            model.reloadAll()
          }),
        InteractiveFlowStep(
          label: "downgraded_next_turn",
          action: {
            let nextTurn = DesignSceneFixtures.harnessApprovalPolicyNextTurnDowngradeModel()
            model.previewSource = nextTurn.previewSource
            model.reloadAll()
          }),
      ]
    )
  }

  func harnessFlowStage(
    _ model: HarnessStreamModel, _ localization: LocalizationStore = .init(language: .ja)
  ) -> some View {
    HarnessTabScreenView(model: model)
      .environment(\.chromeTranslucency, ChromeTranslucency())
      .environment(\.localization, localization)
      .environment(\.chromeFontResolver, ChromeFontResolver())
  }
}
