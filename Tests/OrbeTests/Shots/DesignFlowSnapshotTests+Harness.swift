import SwiftUI
import XCTest

@testable import Orbe

/// ハーネス単一ストリーム UI の振る舞いスナップショット 3 本（ログ開閉・子セッション切替・ターンジャンプ）。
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

  /// 質問単一選択 → 複数問遷移 → 複数選択トグル → 許可ドック巡回。
  func testHarnessInquiryFlow() throws {
    let model = DesignSceneFixtures.makeLiveStreamModel(
      inquiries: DesignSceneFixtures.harnessSampleInquiries(),
      hasRunningTurn: true
    )
    model.focusCoordinator.setSimulatedFocus(.dock)
    try flow(
      "harness_inquiry_flow", size: NSSize(width: 920, height: 680),
      render: { harnessInteractiveFlowStage(model) },
      steps: [
        ("unselected", {}),
        ("single_selected", { model.inquiryDock.handleDockKey(.digit(0), isRepeat: false) }),
        ("question_2_multi", { model.inquiryDock.handleDockKey(.confirm, isRepeat: false) }),
        (
          "multi_toggled",
          {
            model.inquiryDock.handleDockKey(.digit(0), isRepeat: false)
            model.inquiryDock.handleDockKey(.digit(1), isRepeat: false)
          }
        ),
        (
          "permission_dock",
          {
            model.inquiryDock.cycleInquiry(delta: 1)
            model.inquiryDock.handleDockKey(.right, isRepeat: false)
          }
        ),
      ])
  }

  /// 通常入力 → `/` 補完表示・絞り込み → 補完展開 → 稼働中 `Esc` 1 打目アーム。
  func testHarnessComposerFlow() throws {
    let model = DesignSceneFixtures.makeLiveStreamModel(
      inquiries: [],
      hasRunningTurn: true
    )
    model.composer.forcesSlashPopupForPreview = true
    model.composer.setPreviewSlashSkills(DesignSceneFixtures.harnessSampleSlashSkills())
    model.focusCoordinator.setSimulatedFocus(.composer)
    try flow(
      "harness_composer_flow", size: NSSize(width: 920, height: 680),
      render: { harnessInteractiveFlowStage(model) },
      steps: [
        ("idle_draft", { model.composer.updateDraftFromUser("テスト結果を確認してください") }),
        ("slash_open", { model.composer.updateDraftFromUser("/") }),
        ("slash_filtered", { model.composer.updateDraftFromUser("/pl") }),
        ("slash_expanded", { model.composer.completeSlashSelection(via: .tab) }),
        (
          "interrupt_armed",
          {
            model.composer.updateDraftFromUser("")
            _ = model.composer.handleInterruptEscape()
          }
        ),
      ])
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
