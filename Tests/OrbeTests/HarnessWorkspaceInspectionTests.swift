import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 環境が変わったあとの初回接続失敗の裁定（`HarnessWorkspaceInspection.resolveFreshFailure`）と、未明示項目の追従を
/// 伴う再裁定（`refreshFreshDraft`）の契約を守る。非同期失敗の確定と設定・アダプタ変更の調停が共有する。
///
/// 壊れると何が起きるか。ACP の起動失敗が理由を示さずに消える、または原因が解消したのに失敗バナーが残る。
/// 対象 CLI が依然使えないのに古い診断のまま失敗を示し、「ACP アダプタを設定」の遷移先がずれる。
@MainActor
final class HarnessWorkspaceInspectionTests: OrbeTestCase {
  private typealias Inspection = HarnessWorkspaceInspection

  private struct AdapterCase {
    let label: String
    let draft: HarnessDraftConfig
    let statuses: [HarnessAgentKind: HarnessAdapterStatus]
    let defaultKind: Result<HarnessAgentKind, HarnessAdapterError>
    let expected: HarnessConnectFailure?
  }

  private static func environment(
    _ statuses: [HarnessAgentKind: HarnessAdapterStatus]
  ) -> HarnessDraftEnvironment {
    HarnessDraftEnvironment(defaultModels: [:], adapterStatuses: statuses)
  }

  private static func unavailable(
    _ kind: HarnessAgentKind,
    _ error: HarnessAdapterError
  ) -> HarnessAdapterStatus {
    HarnessAdapterStatus(
      kind: kind, customCommand: nil, managedState: .notInstalled, detectedPath: nil,
      nodeToolchain: HarnessNodeToolchain(node: nil, npm: nil), activeSource: nil,
      updateState: nil, resolutionError: error)
  }

  /// `.other` の失敗は未明示 CLI が変わったときだけ解除し、変わらなければ保つ。
  func testOtherFailureClearsOnlyWhenImplicitKindChanged() {
    let failure = HarnessConnectFailure.other("ACP プロセスが終了しました。")
    for (kindChanged, expected) in [(false, failure), (true, nil)]
      as [(Bool, HarnessConnectFailure?)]
    {
      XCTAssertEqual(
        Inspection.resolveFreshFailure(
          updatedDraft: HarnessDraftConfig(kind: .claude), environment: Self.environment([:]),
          defaultKindResult: .success(.claude), currentFailure: failure, kindChanged: kindChanged),
        expected, "kindChanged=\(kindChanged)")
    }
  }

  /// アダプタ起因の失敗は、対象 CLI が利用可能なら解除し、依然使えなければ最新の診断へ差し替えて保つ。
  /// CLI なし（`nil`）なら既定 CLI の解決結果に従う。
  func testAdapterFailureFollowsLatestDiagnosisOfTargetCLI() {
    let failure = HarnessConnectFailure.adapterNotInstalled(.codex)
    let codexDraft = HarnessDraftConfig(kind: .codex)
    let available = DesignSceneFixtures.harnessAdapterStatus(.codex, available: true)
    let nodeMissing = Self.unavailable(.codex, .missingNodeRuntime(.codex))
    let cases: [AdapterCase] = [
      .init(
        label: "対象 CLI が利用可能", draft: codexDraft, statuses: [.codex: available],
        defaultKind: .success(.codex), expected: nil),
      .init(
        label: "対象 CLI が依然利用不可", draft: codexDraft, statuses: [.codex: nodeMissing],
        defaultKind: .success(.claude),
        expected: .from(HarnessAdapterError.missingNodeRuntime(.codex))),
      .init(
        label: "CLI なしで既定 CLI も解決できない", draft: HarnessDraftConfig(kind: nil), statuses: [:],
        defaultKind: .failure(.noAdapterInstalled),
        expected: .from(HarnessAdapterError.noAdapterInstalled)),
      .init(
        label: "CLI なしだが既定 CLI を解決できる", draft: HarnessDraftConfig(kind: nil), statuses: [:],
        defaultKind: .success(.claude), expected: nil),
    ]
    for item in cases {
      XCTAssertEqual(
        Inspection.resolveFreshFailure(
          updatedDraft: item.draft, environment: Self.environment(item.statuses),
          defaultKindResult: item.defaultKind, currentFailure: failure, kindChanged: false),
        item.expected, item.label)
    }
    XCTAssertNil(
      Inspection.resolveFreshFailure(
        updatedDraft: codexDraft, environment: Self.environment([:]),
        defaultKindResult: .success(.codex), currentFailure: nil, kindChanged: true),
      "失敗していなければ失敗を作らない")
  }

  /// 再裁定は最新の既定 CLI・承認ポリシーを未明示項目へ反映し、CLI が変わった `.other` の失敗を解除する。
  /// 明示した CLI は上書きせず、`.other` の失敗も保つ。
  func testRefreshFreshDraftAdoptsImplicitKindBeforeJudgingFailure() {
    var layer = SettingsLayer()
    layer[SettingKeys.harnessDefaultAgent] = "codex"
    layer[SettingKeys.harnessApprovalPolicy] = .ask
    let inspection = Inspection(settings: EffectiveSettings(layer), adapterStatuses: [:])
    let failure = HarnessConnectFailure.other("起動失敗")

    var implicitDraft = HarnessDraftConfig(kind: .claude)
    XCTAssertNil(inspection.refreshFreshDraft(&implicitDraft, failure: failure))
    XCTAssertEqual(implicitDraft.kind, .codex)
    XCTAssertEqual(implicitDraft.approvalPolicy, .ask)

    var explicitDraft = HarnessDraftConfig(kind: .claude, kindIsExplicit: true)
    XCTAssertEqual(inspection.refreshFreshDraft(&explicitDraft, failure: failure), failure)
    XCTAssertEqual(explicitDraft.kind, .claude, "明示した CLI は上書きしない")
  }
}
