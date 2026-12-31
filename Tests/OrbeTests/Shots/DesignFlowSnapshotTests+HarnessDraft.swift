import AppKit
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testHarnessDraftFlow() throws {
    for dark in [true, false] {
      let driver = HarnessDraftFlowDriver(
        usageStore: DesignSceneFixtures.harnessPreviewUsageStore(),
        scene: try HarnessEffortScene())
      let stream = DesignSceneFixtures.harnessDraftModel(
        kind: driver.draft.kind, usageStore: driver.usageStore, actions: driver.actions)
      driver.stream = stream
      stream.efforts = driver.scene.efforts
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
      InteractiveFlowStep(
        label: "model_popover_below", action: { driver.openPopover(.model) },
        ready: { driver.anchor?.isShown ?? false }),
      InteractiveFlowStep(
        label: "switched_to_codex",
        action: { driver.modelPalette?.tap("codex/option/gpt-5.4") }),
      InteractiveFlowStep(
        label: "default_effort",
        action: {
          driver.closePopover()
          driver.selectModel("gpt-5.4", kind: .codex)
          driver.saveDefaultEffort("high")
        }),
      InteractiveFlowStep(
        label: "effort_popover_below", action: { driver.openPopover(.effort) },
        ready: { driver.anchor?.isShown ?? false }),
      InteractiveFlowStep(
        label: "chosen_effort",
        action: {
          driver.effortPalette?.tap("low")
          driver.closePopover()
        }),
      InteractiveFlowStep(
        label: "reselected_model", action: { driver.selectModel("gpt-5.4", kind: .codex) }),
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

@MainActor
@Observable
private final class HarnessDraftFlowDriver {
  private(set) var anchor: HarnessPopoverShotAnchor?
  private(set) var modelPalette: HarnessModelPaletteModel?
  private(set) var approvalPalette: HarnessApprovalPolicyPaletteModel?
  private(set) var effortPalette: HarnessEffortPaletteModel?
  @ObservationIgnored let usageStore: HarnessUsageStore
  @ObservationIgnored let scene: HarnessEffortScene
  @ObservationIgnored weak var stream: HarnessStreamModel?
  @ObservationIgnored private(set) var draft = HarnessDraftConfig(
    kind: .claude, model: "claude-opus-4-7")
  @ObservationIgnored private var pendingFirstInput: HarnessHumanInput?
  @ObservationIgnored private let environment = DesignSceneFixtures.harnessDraftEnvironment(
    available: Set(HarnessAgentKind.allCases))

  init(usageStore: HarnessUsageStore, scene: HarnessEffortScene) {
    self.usageStore = usageStore
    self.scene = scene
    scene.catalog.recordFetched(
      [
        "gpt-5.4": HarnessEffortCandidates(
          options: HarnessEffortScene.codexEfforts, recommended: "medium")
      ], for: .codex, startedAt: .now)
  }

  var actions: HarnessStreamActions {
    HarnessStreamActions(
      onSubmitFreshFirstInput: { [weak self] input in self?.beginConnect(input) ?? false },
      onCancelFreshConnect: { [weak self] in self?.cancelConnect() },
      onSetDraftModel: { [weak self] model, kind in self?.selectModel(model, kind: kind) },
      onClearConnectFailure: { [weak self] in self?.project(.draft(banner: nil)) },
      loadCLICommands: { kind, _ in
        kind == .codex
          ? [
            .init(name: "compact", description: "Summarize conversation to prevent hitting limits"),
            .init(name: "$release-notes", description: "変更履歴からリリースノートを作成する"),
          ] : DesignSceneFixtures.harnessSampleCLICommands()
      },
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

  private func makeEffortPalette(stream: HarnessStreamModel) -> HarnessEffortPaletteModel {
    let target = HarnessEffortPaletteTarget.draft(stream: stream, efforts: scene.efforts)
    return HarnessEffortPaletteModel(
      workspaceId: UUID(), tabId: 1,
      target: HarnessEffortPaletteTarget(
        readState: target.readState,
        applyEffort: .sync { [weak self] value in
          guard let self, let kind = self.draft.kind, let model = self.draft.model else {
            return .rejected("閉じています")
          }
          self.draft.selectEffort(HarnessEffortChoice(kind: kind, model: model, effort: value))
          self.project(.draft(banner: nil))
          return .changed
        },
        efforts: target.efforts),
      localization: LocalizationStore(language: .ja))!
  }

  func saveDefaultEffort(_ value: String) {
    guard let kind = draft.kind, let model = draft.model else { return }
    try? scene.configStore.setDefaultEffort(value, kind: kind, model: model)
  }

  func openPopover(_ kind: HarnessPopoverAnchorKind) {
    guard let stream else { return }
    if kind == .effort {
      effortPalette = makeEffortPalette(stream: stream)
    } else if kind == .approvalPolicy {
      approvalPalette = Self.approvalPalette(stream: stream)
    } else {
      let palette = DesignSceneFixtures.harnessDraftModelPopoverModel(
        stream: stream, usageStore: usageStore,
        onApply: { [weak stream] selection in
          guard let stream else { return .rejected("閉じています") }
          let model: String? =
            switch selection.model {
            case .explicit(let id): id
            case .cliDefault: nil
            }
          stream.actions.onSetDraftModel(model, selection.kind)
          stream.usageStore?.refreshIfStale(kinds: [selection.kind])
          return .switched(kind: selection.kind, model: stream.draftPresentation?.model)
        })
      palette.onDismiss = { [weak self] in self?.closePopover() }
      modelPalette = palette
    }
    anchor = HarnessPopoverShotAnchor(stream: stream, kind: kind)
  }

  func closePopover() {
    anchor = nil
    modelPalette = nil
    approvalPalette = nil
    effortPalette = nil
    stream?.activePopoverKind = nil
    stream?.popoverAnchorHost.stopTracking()
    if let composer = stream?.focusCoordinator.composerTextView {
      composer.window?.makeFirstResponder(composer)
    }
  }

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

  func restoreLastSelection() {
    project(.draft(banner: nil))
  }

  func failAllCandidates() {
    guard let stream else { return }
    let banner = stream.fallbackUnavailableBanner(
      earliestRecoveryAt: DesignSceneFixtures.designOpenedAt.addingTimeInterval(42 * 60 + 30),
      hasAdapterProblemOnly: false)
    project(.draft(banner: banner))
  }

  func selectModel(_ model: String?, kind: HarnessAgentKind) {
    draft.select(kind: kind, model: model)
    project(.draft(banner: nil))
  }

  private func beginConnect(_ input: HarnessHumanInput) -> Bool {
    pendingFirstInput = input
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
    recovered: HarnessHumanInput? = nil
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
    if let recovered {
      stream.failedFreshInput = recovered
      stream.composer.forceRestoreUnsentFirstInput(recovered.text)
    }
    stream.reloadAll()
  }
}

private struct HarnessDraftFlowStage: View {
  let stream: HarnessStreamModel
  let driver: HarnessDraftFlowDriver

  var body: some View {
    ZStack {
      HarnessTabScreenView(model: stream)
      if let anchor = driver.anchor, let geometry = anchor.geometry {
        HarnessAnchoredPopoverOverlay(
          kind: anchor.kind, preferredWidth: driver.effortPalette?.preferredWidth,
          anchor: geometry, topSafeInset: Theme.Space.step, onDismiss: {},
          content: { maxHeight in
            if let palette = driver.effortPalette {
              HarnessEffortPopoverCard(model: palette, maxHeight: maxHeight)
            } else if let palette = driver.approvalPalette {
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
