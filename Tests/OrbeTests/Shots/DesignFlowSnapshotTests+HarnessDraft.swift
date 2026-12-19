import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// 0 ターン目ドラフトの操作の流れ（直近選択の復元 → 溝切替 → ポップオーバー・`/` 補完 → 初回送信 → 中断 → 失敗 →
/// ドラフトへ戻る → 全候補不可のバナー）。
extension DesignFlowSnapshotTests {
  func testHarnessDraftFlow() throws {
    for dark in [true, false] {
      let driver = HarnessDraftFlowDriver(
        usageStore: DesignSceneFixtures.harnessPreviewUsageStore())
      let stream = DesignSceneFixtures.harnessDraftModel(
        kind: driver.draft.kind, usageStore: driver.usageStore, actions: driver.actions)
      driver.stream = stream
      try runInteractiveHarnessFlow(
        InteractiveFlowTarget(
          name: "harness_draft_flow", model: stream, focus: .composer,
          size: NSSize(width: 920, height: 680), dark: dark),
        root: HarnessDraftFlowStage(stream: stream, driver: driver),
        steps: harnessDraftFlowSteps(stream: stream, driver: driver))
    }
  }

  private func harnessDraftFlowSteps(
    stream: HarnessStreamModel, driver: HarnessDraftFlowDriver
  ) -> [InteractiveFlowStep] {
    let firstInput = "単一ストリーム UI の設計案を確認してください。"
    return [
      InteractiveFlowStep(label: "landing", action: { driver.restoreLastSelection() }),
      InteractiveFlowStep(label: "groove_codex", action: { stream.selectDraftCLI(.codex) }),
      InteractiveFlowStep(
        label: "model_popover_below", action: { driver.openPopover(.model) },
        ready: { driver.anchor?.isShown ?? false }),
      InteractiveFlowStep(
        label: "slash_below",
        action: {
          driver.closePopover()
          stream.composer.updateDraftFromUser("/")
        },
        ready: { stream.composer.slashCandidates.count >= 5 }),
      InteractiveFlowStep(
        label: "approval_popover_below",
        action: {
          stream.composer.updateDraftFromUser("")
          driver.openPopover(.approvalPolicy)
        },
        ready: { driver.anchor?.isShown ?? false }),
      InteractiveFlowStep(
        label: "connecting",
        action: {
          driver.closePopover()
          stream.composer.updateDraftFromUser(firstInput)
          stream.submitComposer()
        }),
      InteractiveFlowStep(label: "interrupted", action: { stream.interruptConversation() }),
      InteractiveFlowStep(
        label: "connect_failed",
        action: {
          stream.submitComposer()
          driver.failConnect(detail: "ACP 実行ファイルが見つかりません: codex-acp")
        }),
      InteractiveFlowStep(label: "returned_to_draft", action: { stream.returnToDraft() }),
      InteractiveFlowStep(
        label: "all_candidates_unavailable", action: { driver.failAllCandidates() }),
    ]
  }
}

/// 撮影用の `WindowController` 役。ドラフト構成を持ち、操作のたびにプレビュー元を差し替えて投影し直す。
/// ポップオーバーは本番と同じく開くたびにモデルを作り、閉じたら窓の焦点を入力欄へ戻す。
@MainActor
@Observable
private final class HarnessDraftFlowDriver {
  private(set) var anchor: HarnessPopoverShotAnchor?
  private(set) var modelPalette: HarnessModelPaletteModel?
  private(set) var approvalPalette: HarnessApprovalPolicyPaletteModel?
  @ObservationIgnored let usageStore: HarnessUsageStore
  @ObservationIgnored weak var stream: HarnessStreamModel?
  @ObservationIgnored private(set) var draft = HarnessDraftConfig(
    kind: .claude, model: "claude-opus-4-7")
  @ObservationIgnored private var pendingFirstInput: String?
  @ObservationIgnored private let lastManualModels: [HarnessAgentKind: String] = [
    .claude: "claude-opus-4-7", .codex: "gpt-5.4",
  ]
  @ObservationIgnored private let environment = DesignSceneFixtures.harnessDraftEnvironment(
    available: Set(HarnessAgentKind.allCases))

  init(usageStore: HarnessUsageStore) {
    self.usageStore = usageStore
  }

  var actions: HarnessStreamActions {
    HarnessStreamActions(
      onSubmitFreshFirstInput: { [weak self] raw in self?.beginConnect(raw) ?? false },
      onCancelFreshConnect: { [weak self] in self?.cancelConnect() },
      onSelectDraftCLI: { [weak self] kind in self?.selectCLI(kind) },
      onReturnToDraft: { [weak self] in self?.project(.draft(banner: nil)) },
      loadTrustedSkills: { _ in DesignSceneFixtures.harnessSampleSlashSkills() })
  }

  private static func approvalPalette(stream: HarnessStreamModel)
    -> HarnessApprovalPolicyPaletteModel
  {
    HarnessApprovalPolicyPaletteModel(
      workspaceId: UUID(), tabId: 1,
      target: HarnessApprovalPolicyPaletteTarget(
        readState: { [weak stream] in
          guard let draft = stream?.draftPresentation else { return nil }
          return HarnessApprovalPolicyTargetState(
            kind: draft.kind, currentPolicy: draft.approvalPolicy, blocker: nil,
            hasRunningNextTurnApprovalSession: false)
        },
        applyPolicy: .sync { .switched($0) }),
      localization: LocalizationStore(language: .ja))!
  }

  func openPopover(_ kind: HarnessPopoverAnchorKind) {
    guard let stream else { return }
    if kind == .approvalPolicy {
      approvalPalette = Self.approvalPalette(stream: stream)
    } else {
      modelPalette = DesignSceneFixtures.harnessDraftModelPopoverModel(
        stream: stream, usageStore: usageStore)
    }
    anchor = HarnessPopoverShotAnchor(stream: stream, kind: kind)
  }

  func closePopover() {
    anchor = nil
    modelPalette = nil
    approvalPalette = nil
    stream?.activePopoverKind = nil
    stream?.popoverAnchorHost.stopTracking()
    if let composer = stream?.focusCoordinator.composerTextView {
      composer.window?.makeFirstResponder(composer)
    }
  }

  /// 初回接続が失敗した結果を投影する（未送信の初回入力は入力欄へ戻る）。
  func failConnect(detail: String) {
    let recovered = pendingFirstInput
    pendingFirstInput = nil
    let banner = HarnessStreamBanner(
      tone: .danger, isConnecting: false,
      message: .formatString(.harnessBannerFreshConnectFailed, detail),
      primaryAction: .retryFreshSubmit, secondaryActions: [.openModelPalette],
      dismissAction: .returnToDraft)
    project(.stream(banner: banner), failure: true, recovered: recovered)
  }

  /// 直近に手動で選んだ CLI とモデルでドラフトを開いた状態を投影する。
  func restoreLastSelection() {
    project(.draft(banner: nil))
  }

  /// 優先順の全候補が使えず起動を止めた結果を投影する（ドラフトのまま上端にバナー）。
  func failAllCandidates() {
    guard let stream else { return }
    let banner = stream.fallbackUnavailableBanner(
      earliestRecoveryAt: DesignSceneFixtures.designOpenedAt.addingTimeInterval(42 * 60 + 30),
      hasAdapterProblemOnly: false)
    project(.draft(banner: banner))
  }

  private func selectCLI(_ kind: HarnessAgentKind) {
    draft.select(kind: kind, model: lastManualModels[kind])
    project(.draft(banner: nil))
  }

  private func beginConnect(_ raw: String) -> Bool {
    pendingFirstInput = raw
    project(.stream(banner: nil), connecting: true)
    return true
  }

  private func cancelConnect() {
    let recovered = pendingFirstInput
    pendingFirstInput = nil
    project(.draft(banner: nil), recovered: recovered)
  }

  private func project(
    _ mode: HarnessStreamScreenMode, connecting: Bool = false, failure: Bool = false,
    recovered: String? = nil
  ) {
    guard let stream else { return }
    let presentation = HarnessDraftPresentation(draft: draft, environment: environment)
    var source = HarnessStreamModel.PreviewSource(
      screenMode: mode, cwd: "/Users/demo/github/orbe", sessions: [], entriesBySession: [:],
      pendingBySession: [:], activeGroupsByParent: [:], inquiries: [], waitsBySession: [:])
    source.approvalPolicy = presentation.approvalPolicy
    source.previewNow = DesignSceneFixtures.designOpenedAt
    source.workingLocation = DesignSceneFixtures.harnessWorkingLocation()
    source.draftPresentation = presentation
    source.isFreshConnecting = connecting
    source.isFreshFailure = failure
    source.pendingFirstInput = connecting ? pendingFirstInput : nil
    source.connectingStartedAt = connecting ? DesignSceneFixtures.harnessPreviewTurnStartedAt : nil
    stream.previewSource = source
    stream.reloadAll(recoveredUnsentFirstInput: recovered)
  }
}

/// ハーネス画面の上に、開いているポップオーバーを本番と同じ層で重ねる（画面側の同一性を保ち焦点を失わない）。
private struct HarnessDraftFlowStage: View {
  let stream: HarnessStreamModel
  let driver: HarnessDraftFlowDriver

  var body: some View {
    ZStack {
      HarnessTabScreenView(model: stream)
      if let anchor = driver.anchor, let geometry = anchor.geometry {
        HarnessAnchoredPopoverOverlay(
          kind: anchor.kind, anchor: geometry, topSafeInset: Theme.Space.step, onDismiss: {},
          content: { maxHeight in
            if let palette = driver.approvalPalette {
              HarnessApprovalPolicyPopoverCard(model: palette, maxHeight: maxHeight)
            } else if let palette = driver.modelPalette {
              HarnessModelPopoverCard(model: palette, maxHeight: maxHeight)
            }
          }
        )
        .onAppear { anchor.markShown() }
      }
    }
    .environment(\.chromeTranslucency, ChromeTranslucency())
    .environment(\.localization, LocalizationStore(language: .ja))
    .environment(\.chromeFontResolver, ChromeFontResolver())
  }
}
