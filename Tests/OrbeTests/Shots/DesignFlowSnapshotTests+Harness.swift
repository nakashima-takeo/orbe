import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネス単一ストリーム UI の振る舞いスナップショット（ログ開閉・子セッション切替・ターンジャンプ・確認ドック・入力欄・補助パレット）。
extension DesignFlowSnapshotTests {
  /// 個別クリックによる diff 展開 → `⌃O` 全展開 → `⌃O` 全折りたたみ。
  func testHarnessStreamLogs() throws {
    let model = DesignSceneFixtures.harnessRichStreamModel()
    let diffLogId = try XCTUnwrap(
      model.displayedCommittedItems.first { item in
        if case .log(let log) = item.kind { return log.diffStats != nil }
        return false
      }?.id)
    try flow(
      "harness_stream_logs", size: NSSize(width: 920, height: 680),
      render: { harnessFlowStage(model) },
      steps: [
        ("collapsed", {}),
        ("diff_open", { model.toggleLogExpanded(diffLogId) }),
        ("expand_all", { model.toggleExpandAllLogs() }),
        ("collapse_all", { model.toggleExpandAllLogs() }),
      ])
  }

  /// 親 `s1` → `開く ›` で子 `s2` → 孫 `s6`（3 段パンくず）→ `⌘⌥↓` 巡回 → パンくず `s1 親` 復帰。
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

  /// `⌥↑` / `⌥↓` によるターン単位の前後ジャンプと端到達クランプ（1 枚の host を再利用してスクロールを維持）。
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

  /// 質問単一選択 → 複数問遷移 → 複数選択トグル → 許可ドック巡回（1 枚の host と実焦点で維持）。
  func testHarnessInquiryFlow() throws {
    let model = DesignSceneFixtures.makeLiveStreamModel(
      inquiries: DesignSceneFixtures.harnessSampleInquiries(),
      hasRunningTurn: true
    )
    try runInteractiveHarnessFlow(
      name: "harness_inquiry_flow",
      model: model,
      focus: .dock,
      size: NSSize(width: 920, height: 680),
      steps: [
        InteractiveFlowStep(label: "unselected", action: {}),
        InteractiveFlowStep(
          label: "single_selected",
          action: { model.inquiryDock.handleDockKey(.digit(0), isRepeat: false) }),
        InteractiveFlowStep(
          label: "question_2_multi",
          action: { model.inquiryDock.handleDockKey(.confirm, isRepeat: false) }),
        InteractiveFlowStep(
          label: "multi_toggled",
          action: {
            model.inquiryDock.handleDockKey(.digit(0), isRepeat: false)
            model.inquiryDock.handleDockKey(.digit(1), isRepeat: false)
          }),
        InteractiveFlowStep(
          label: "permission_dock",
          action: {
            model.inquiryDock.cycleInquiry(delta: 1)
            model.inquiryDock.handleDockKey(.right, isRepeat: false)
          }),
      ]
    )
  }

  /// 通常入力 → `/` 補完表示・絞り込み → 補完展開 → 稼働中 `Esc` 1 打目アーム（実焦点＋実補完経路）。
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

  private struct InteractiveFlowStep {
    let label: String
    let action: () -> Void
    var ready: (() -> Bool)?
  }

  private func runInteractiveHarnessFlow(
    name: String,
    model: HarnessStreamModel,
    focus: HarnessFocusCoordinator.ActiveFocus,
    size: NSSize,
    steps: [InteractiveFlowStep]
  ) throws {
    let appearance = NSAppearance(named: .darkAqua)
    let host = NSHostingView(
      rootView: harnessInteractiveFlowStage(model).frame(width: size.width, height: size.height))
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
      let url = dir.appendingPathComponent(String(format: "%@_%02d_%@.png", name, idx, step.label))
      try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
      print("[flow] wrote \(url.path)")
    }
  }

  /// `model` パレット絞り込み・エラー表示 → `sessions` パレット選択切替。
  func testHarnessPalettesFlow() throws {
    let size = NSSize(width: 680, height: 520)
    let modelPalette = DesignSceneFixtures.harnessModelPaletteModel(withError: false)
    let sessionsPalette = DesignSceneFixtures.harnessSessionsPaletteModel(activeSessionId: "s1")
    var showsSessions = false
    try flow(
      "harness_palettes_flow", size: size,
      render: {
        harnessPaletteFlowStage(
          showsSessions ? sessionsPalette.render : modelPalette.render,
          canvas: size
        )
      },
      steps: [
        ("model_open", {}),
        (
          "model_filter",
          {
            modelPalette.render.query = "sonnet"
            modelPalette.render.onQueryChange()
          }
        ),
        (
          "model_error",
          {
            modelPalette.render.query = ""
            modelPalette.render.onQueryChange()
            modelPalette.setError("ターン進行中のためモデルを切り替えられません。")
          }
        ),
        ("sessions_open", { showsSessions = true }),
        (
          "sessions_move",
          {
            sessionsPalette.render.move(1)
            sessionsPalette.render.move(1)
          }
        ),
      ])
  }

  /// 承認ポリシーパレット（選択移動・次ターン反映案内・拒否エラー・切替中ブロック）。
  func testHarnessApprovalPolicyPaletteFlow() throws {
    let paletteSize = NSSize(width: 680, height: 520)
    let palette = DesignSceneFixtures.harnessApprovalPolicyPaletteModel(currentPolicy: .auto)
    try flow(
      "harness_approval_policy_palette_flow", size: paletteSize,
      render: { harnessPaletteFlowStage(palette.render, canvas: paletteSize) },
      steps: [
        ("open_auto", {}),
        ("select_never", { palette.render.move(1) }),
        (
          "next_turn_notice",
          {
            palette.update(
              snapshot: .init(
                kind: .codex, currentPolicy: .never, blocker: nil,
                hasRunningNextTurnApprovalSession: true))
          }
        ),
        (
          "rejected_error",
          { palette.setError("親セッション（codex）は承認ポリシー「確認なし」に対応するモードを備えていません。") }
        ),
        (
          "blocked_switching",
          {
            palette.setError(nil)
            palette.update(
              snapshot: .init(
                kind: .codex, currentPolicy: .auto, blocker: .switching,
                hasRunningNextTurnApprovalSession: true))
          }
        ),
      ])
  }

  /// 確認ドックからの `確認なし` 昇格および `codex` 進行中ターン引き下げ時の次ターン反映注意ピル遷移。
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

  private func harnessFlowStage(_ model: HarnessStreamModel) -> some View {
    HarnessTabScreenView(model: model)
      .environment(\.chromeTranslucency, ChromeTranslucency())
      .environment(\.localization, LocalizationStore(language: .ja))
      .environment(\.chromeFontResolver, ChromeFontResolver())
  }

  private func harnessInteractiveFlowStage(_ model: HarnessStreamModel) -> some View {
    HarnessTabScreenView(
      model: model,
      dock: { HarnessInquiryDockView(model: model.inquiryDock, stream: model) },
      footer: { HarnessComposerFooterView(model: model.composer, stream: model) }
    )
    .environment(\.chromeTranslucency, ChromeTranslucency())
    .environment(\.localization, LocalizationStore(language: .ja))
    .environment(\.chromeFontResolver, ChromeFontResolver())
  }

  private func harnessPaletteFlowStage(_ palette: PaletteModel, canvas: NSSize) -> some View {
    paletteOverlaySnapshot(palette, canvas: canvas)
      .environment(\.chromeTranslucency, ChromeTranslucency())
      .environment(\.localization, LocalizationStore(language: .ja))
      .environment(\.chromeFontResolver, ChromeFontResolver())
  }
}
