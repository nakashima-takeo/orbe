import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessWorkspaceInspectionTests: OrbeTestCase {
  private typealias Inspection = HarnessWorkspaceInspection
  private typealias Fixture = HarnessFallbackFixtures

  private static func inspection(
    statuses: [HarnessAgentKind: HarnessAdapterStatus],
    chain: [HarnessFallbackCandidate] = [],
    manual: HarnessManualSelection? = nil,
    quotas: [HarnessCLIQuota] = [],
    settings: SettingsLayer = SettingsLayer()
  ) -> Inspection {
    var fallback = HarnessFallbackConfigState()
    fallback.globalChain = chain
    if let manual {
      fallback.lastManualAgent = manual.kind
      fallback.lastManualCLIModels[manual.kind] = manual.model
    }
    let effective = EffectiveSettings(settings)
    return Inspection(
      settings: effective,
      environment: HarnessDraftEnvironment(adapterStatuses: statuses),
      config: HarnessConfigSnapshot(
        isAvailable: true, unavailableReason: nil, fallback: fallback),
      workspaceId: UUID(),
      policy: HarnessFallbackPolicyContext(
        threshold: effective[SettingKeys.harnessFallbackThreshold],
        overagePolicy: effective[SettingKeys.harnessFallbackOverage], reservedPools: [],
        quotasByKind: Dictionary(uniqueKeysWithValues: quotas.map { ($0.kind, $0) }),
        adapterStatuses: statuses, modelHints: .empty, now: Fixture.now))
  }

  private static func unavailable(
    _ kind: HarnessAgentKind,
    _ error: HarnessAdapterError
  ) -> HarnessAdapterStatus {
    HarnessAdapterStatus(
      kind: kind, customCommand: nil, managedState: .notInstalled, detectedPath: nil,
      nodeToolchain: HarnessNodeToolchain(node: nil, npm: nil), resolution: .failed(error),
      updateState: nil)
  }

  func testInitialDraftPrefersManualSelectionThenChainThenFirstAvailable() {
    let statuses = Fixture.statuses(available: [.codex, .agy])
    let chain = [
      Fixture.candidate(.claude, "claude-opus-4-6"), Fixture.candidate(.agy, "gemini-3-pro"),
    ]

    let manual = Self.inspection(
      statuses: statuses, chain: chain, manual: HarnessManualSelection(kind: .claude, model: "m1")
    ).makeInitialDraft()
    XCTAssertEqual(manual.kind, .claude, "直近の手動選択はアダプタの可否に関係なく復元する")
    XCTAssertEqual(manual.model, "m1")

    let fromChain = Self.inspection(statuses: statuses, chain: chain).makeInitialDraft()
    XCTAssertEqual(fromChain.kind, .agy, "未導入の claude を飛ばして全体順の次の候補")
    XCTAssertEqual(fromChain.model, "gemini-3-pro")

    let firstAvailable = Self.inspection(statuses: statuses).makeInitialDraft()
    XCTAssertEqual(firstAvailable.kind, .codex)
    XCTAssertNil(firstAvailable.model)

    XCTAssertNil(Self.inspection(statuses: Fixture.statuses(available: [])).makeInitialDraft().kind)

    var askLayer = SettingsLayer()
    askLayer[SettingKeys.harnessApprovalPolicy] = .ask
    XCTAssertEqual(
      Self.inspection(statuses: statuses, settings: askLayer).makeInitialDraft().approvalPolicy,
      .ask)
  }

  func testOtherFailureClearsOnlyWhenSelectedCLIChanges() {
    let failure = HarnessConnectFailure.other("ACP プロセスが終了しました。")
    let inspection = Self.inspection(statuses: Fixture.statuses())
    for (kindChanged, expected) in [(false, failure), (true, nil)]
      as [(Bool, HarnessConnectFailure?)]
    {
      XCTAssertEqual(
        inspection.resolveFreshFailure(
          updatedDraft: HarnessDraftConfig(kind: .claude), currentFailure: failure,
          kindChanged: kindChanged),
        expected, "kindChanged=\(kindChanged)")
    }
  }

  func testAdapterFailureFollowsLatestDiagnosisOfTargetCLI() {
    let failure = HarnessConnectFailure.adapterNotInstalled(.codex)
    let codexDraft = HarnessDraftConfig(kind: .codex)

    XCTAssertNil(
      Self.inspection(statuses: Fixture.statuses(available: [.codex])).resolveFreshFailure(
        updatedDraft: codexDraft, currentFailure: failure, kindChanged: false),
      "対象 CLI が利用可能")
    XCTAssertEqual(
      Self.inspection(statuses: [.codex: Self.unavailable(.codex, .missingNodeRuntime(.codex))])
        .resolveFreshFailure(updatedDraft: codexDraft, currentFailure: failure, kindChanged: false),
      .from(HarnessAdapterError.missingNodeRuntime(.codex)), "対象 CLI が依然利用不可")
    XCTAssertEqual(
      Self.inspection(statuses: Fixture.statuses(available: [.claude])).resolveFreshFailure(
        updatedDraft: HarnessDraftConfig(kind: .claude), currentFailure: failure,
        kindChanged: false),
      failure, "選択中の CLI が使えても、退避先の失敗は保つ")
    XCTAssertEqual(
      Self.inspection(statuses: [:]).resolveFreshFailure(
        updatedDraft: HarnessDraftConfig(kind: nil), currentFailure: .adapterNotInstalled(nil),
        kindChanged: false),
      .from(HarnessAdapterError.noAdapterInstalled), "CLI が未解決")
    XCTAssertNil(
      Self.inspection(statuses: [:]).resolveFreshFailure(
        updatedDraft: codexDraft, currentFailure: nil, kindChanged: true),
      "失敗していなければ失敗を作らない")
  }

  func testAllCandidatesUnavailableIsReresolved() {
    let chain = [Fixture.candidate(.claude, "claude-opus-4-6")]
    let draft = HarnessDraftConfig(kind: .claude, model: "claude-opus-4-6")
    let reached = [Fixture.quota(.claude, pools: [Fixture.pool("plan", fiveHour: 100)])]
    let blocked = Self.inspection(statuses: Fixture.statuses(), chain: chain, quotas: reached)
    guard case .allCandidatesUnavailable(let resolution) = blocked.resolveRootLaunch(for: draft)
    else { return XCTFail("前提: 全候補不可") }
    let failure = HarnessConnectFailure.allFallbackCandidatesUnavailable(resolution)

    XCTAssertEqual(
      blocked.resolveFreshFailure(updatedDraft: draft, currentFailure: failure, kindChanged: false),
      failure, "依然不可なら保つ")
    XCTAssertNil(
      Self.inspection(statuses: Fixture.statuses(), chain: chain).resolveFreshFailure(
        updatedDraft: draft, currentFailure: failure, kindChanged: false),
      "利用枠が回復したら解除する")
  }

  func testRefreshFreshDraftFillsUnresolvedKindAndImplicitApprovalPolicy() {
    var layer = SettingsLayer()
    layer[SettingKeys.harnessApprovalPolicy] = .ask
    let inspection = Self.inspection(
      statuses: Fixture.statuses(available: [.codex]), settings: layer)
    let failure = HarnessConnectFailure.other("起動失敗")

    var unresolved = HarnessDraftConfig(kind: nil)
    XCTAssertNil(
      inspection.refreshFreshDraft(&unresolved, failure: failure, availabilityChanged: false))
    XCTAssertEqual(unresolved.kind, .codex)
    XCTAssertEqual(unresolved.approvalPolicy, .ask)

    var resolved = HarnessDraftConfig(kind: .claude)
    resolved.selectApprovalPolicy(.never)
    XCTAssertEqual(
      inspection.refreshFreshDraft(&resolved, failure: failure, availabilityChanged: false),
      failure)
    XCTAssertEqual(resolved.kind, .claude, "解決済みの CLI は上書きしない")
    XCTAssertEqual(resolved.approvalPolicy, .never, "明示した承認ポリシーは上書きしない")
  }

  func testAvailabilityChangeReselectsOnlyAutomaticSelection() {
    let agyOnly = Self.inspection(statuses: Fixture.statuses(available: [.agy]))
    let claudeAdded = Self.inspection(statuses: Fixture.statuses(available: [.claude, .agy]))
    let refreshed = { (draft: HarnessDraftConfig, inspection: Inspection) in
      var draft = draft
      _ = inspection.refreshFreshDraft(&draft, failure: nil, availabilityChanged: true)
      return draft.kind
    }

    let automatic = agyOnly.makeInitialDraft()
    XCTAssertEqual(automatic.kind, .agy, "前提: agy だけが使える")
    XCTAssertEqual(refreshed(automatic, claudeAdded), .claude)
    XCTAssertEqual(refreshed(claudeAdded.makeInitialDraft(), agyOnly), .agy, "使えなくなったら戻る")

    var chosen = automatic
    chosen.select(kind: .agy, model: nil)
    XCTAssertEqual(refreshed(chosen, claudeAdded), .agy, "利用者が選んだもの")
    var submitted = automatic
    submitted.fixSelection()
    XCTAssertEqual(refreshed(submitted, claudeAdded), .agy, "送信を始めたもの")
    let statuses = Fixture.statuses()
    let fromManual = Self.inspection(
      statuses: statuses, manual: HarnessManualSelection(kind: .codex, model: nil)
    ).makeInitialDraft()
    let manualChangedElsewhere = Self.inspection(
      statuses: statuses, manual: HarnessManualSelection(kind: .agy, model: nil))
    XCTAssertEqual(refreshed(fromManual, manualChangedElsewhere), .codex, "直近の手動選択から決まったもの")
  }
}
