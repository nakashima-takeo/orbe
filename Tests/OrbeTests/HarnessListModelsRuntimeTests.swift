import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `ListModels` の応答（CLI ごとの利用可否・モデル候補・モデルに効く枠と上限到達・温存・退避しきい値・利用枠）と、
/// フォールバックの判定材料の変更を 1 つの口へ集める配信を、本物のランタイムの結線と呼び出し元 workspace の設定で守る。
///
/// 壊れると何が起きるか: エージェントが別 workspace のアダプタ設定で一覧を受け取る、未取得の CLI の候補が空のまま
/// 返る、上限に達したモデルや温存中のモデルを使える扱いで子エージェントに選ぶ。温存や使用量が変わっても
/// フッター帯・`⌘M`・全候補不可バナーが古い判定のまま残る。
@MainActor
final class HarnessListModelsRuntimeTests: OrbeTestCase {
  private let workspace = UUID()

  /// 呼び出し元 workspace のカスタムコマンドで未取得の CLI の候補を取得し、各モデルに効く枠と上限到達を添えて返す。
  func testListModelsFetchesWithCallerWorkspaceSettingsAndMarksExhaustedModels() throws {
    let provider = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    let command = "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    runtime.effectiveSettingsForWorkspace = { [workspace] id in
      var layer = SettingsLayer()
      if id == workspace { layer[SettingKeys.harnessAdapterCommand(for: .codex)] = command }
      return EffectiveSettings(layer)
    }
    provider.outcomes.set([
      .codex: .fetched(
        choice: HarnessModelChoice(
          configId: "model", currentValue: "gpt-5.4",
          options: [
            HarnessACPSelectOption(value: "gpt-5.4", name: "GPT-5.4"),
            HarnessACPSelectOption(value: "gpt-5.2", name: "GPT-5.2"),
          ]),
        origin: .acp)
    ])
    let quota = try XCTUnwrap(
      HarnessJSONValue.parse(
        line: Data(
          (#"{"pools":[{"poolId":"codex","state":"available","meters":["#
            + #"{"meterId":"primary","usedPercent":30,"window":"PT5H"}]},"#
            + #"{"poolId":"gpt-5.4","state":"available","meters":["#
            + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]}]}"#).utf8)))
    runtime.usageStore.handleSignal(
      .quotaStatusUpdated(kind: .codex, status: try XCTUnwrap(HarnessACPDecode.quotaStatus(quota))))

    let json = try HarnessEngineTestSupport.awaitMain {
      try await runtime.listModels(
        HarnessListModelsInput(cli: .codex, refresh: false), workspaceId: self.workspace,
        currentHub: nil)
    }

    XCTAssertEqual(provider.calls.get().map(\.command), [command])
    let root = try XCTUnwrap(HarnessJSONValue.parse(line: Data(json.utf8)))
    let codex = try XCTUnwrap(root["clis"]?.arrayValue?.first)
    XCTAssertEqual(codex["cli"], .string("codex"))
    XCTAssertEqual(codex["available"], .bool(true))
    XCTAssertEqual(codex["currentModel"], .string("gpt-5.4"))
    let models = try XCTUnwrap(codex["models"]?.arrayValue)
    XCTAssertEqual(models.map { $0["id"] }, [.string("gpt-5.4"), .string("gpt-5.2")])
    XCTAssertEqual(
      models.map { $0["poolIds"] }, [.array([.string("gpt-5.4")]), .array([.string("codex")])])
    XCTAssertEqual(models.map { $0["exhausted"] }, [.bool(true), .bool(false)])
    XCTAssertEqual(codex["quota"]?["state"], .string("loaded"))
  }

  /// 各モデルに温存・退避しきい値への到達・利用可否を添え、CLI ごとに温存中のプール、応答全体に切替条件を返す。
  func testListModelsReportsReservationThresholdAndAvailabilityPerModel() throws {
    let provider = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    let command = "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommand(for: .codex)] = command
      layer[SettingKeys.harnessFallbackThreshold] = .percent90
      return EffectiveSettings(layer)
    }
    provider.outcomes.set([
      .codex: .fetched(
        choice: HarnessModelChoice(
          configId: "model", currentValue: "gpt-5.4",
          options: [
            HarnessACPSelectOption(value: "gpt-5.4", name: "GPT-5.4"),
            HarnessACPSelectOption(value: "gpt-5.2", name: "GPT-5.2"),
          ]),
        origin: .acp)
    ])
    let quota = try XCTUnwrap(
      HarnessJSONValue.parse(
        line: Data(
          (#"{"pools":[{"poolId":"codex","state":"available","meters":["#
            + #"{"meterId":"primary","usedPercent":92,"window":"PT5H"}]},"#
            + #"{"poolId":"gpt-5.4","state":"available","meters":["#
            + #"{"meterId":"primary","usedPercent":10,"window":"PT5H"}]}]}"#).utf8)))
    runtime.usageStore.handleSignal(
      .quotaStatusUpdated(kind: .codex, status: try XCTUnwrap(HarnessACPDecode.quotaStatus(quota))))
    try runtime.configStore.setPoolReserved(true, kind: .codex, poolId: "gpt-5.4")

    let json = try HarnessEngineTestSupport.awaitMain {
      try await runtime.listModels(
        HarnessListModelsInput(cli: .codex, refresh: false), workspaceId: self.workspace,
        currentHub: nil)
    }

    let root = try XCTUnwrap(HarnessJSONValue.parse(line: Data(json.utf8)))
    XCTAssertEqual(root["policy"]?["thresholdPercent"], .int(90))
    XCTAssertEqual(root["policy"]?["overage"], .string("never"))
    let codex = try XCTUnwrap(root["clis"]?.arrayValue?.first)
    let models = try XCTUnwrap(codex["models"]?.arrayValue)
    XCTAssertEqual(models.map { $0["id"] }, [.string("gpt-5.4"), .string("gpt-5.2")])
    XCTAssertEqual(models.map { $0["reserved"] }, [.bool(true), .bool(false)])
    XCTAssertEqual(models.map { $0["thresholdReached"] }, [.bool(false), .bool(true)])
    XCTAssertEqual(models.map { $0["exhausted"] }, [.bool(false), .bool(false)])
    XCTAssertEqual(models.map { $0["available"] }, [.bool(false), .bool(false)])
    XCTAssertEqual(codex["quota"]?["reservedPoolIds"], .array([.string("gpt-5.4")]))
    let pools = try XCTUnwrap(codex["quota"]?["pools"]?.arrayValue)
    XCTAssertEqual(pools.map { $0["reserved"] }, [.bool(false), .bool(true)])
    XCTAssertEqual(pools.map { $0["thresholdReached"] }, [.bool(true), .bool(false)])
  }

  /// 優先順・温存・使用量・切替条件・アダプタ構成の変更は 1 つの口で購読リビジョンを進めて理由を伝え、
  /// 判定に効かない直近の手動選択の記録では進めない。
  func testFallbackPolicyChangesAreDeliveredThroughSingleSignal() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    var reasons: [HarnessFallbackPolicyChangeReason] = []
    runtime.onFallbackPolicyChanged = { reasons.append($0) }
    let start = runtime.policySignals.revision

    try runtime.configStore.recordManualSelection(kind: .codex, model: "gpt-5.4")
    XCTAssertEqual(runtime.policySignals.revision, start, "手動選択の記録は判定材料ではない")
    XCTAssertEqual(reasons, [])

    let quota = try XCTUnwrap(
      HarnessJSONValue.parse(
        line: Data(#"{"pools":[{"poolId":"codex","state":"available","meters":[]}]}"#.utf8)))
    let changes: [(HarnessFallbackPolicyChangeReason, () throws -> Void)] = [
      (
        .config(.fallbackPriorities),
        {
          try runtime.configStore.setGlobalFallbackPriority(
            [HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4")], scope: .global)
        }
      ),
      (
        .config(.reservedPools),
        { try runtime.configStore.setPoolReserved(true, kind: .codex, poolId: "codex") }
      ),
      (
        .usage(.codex),
        {
          runtime.usageStore.handleSignal(
            .quotaStatusUpdated(
              kind: .codex, status: try XCTUnwrap(HarnessACPDecode.quotaStatus(quota))))
        }
      ),
      (.settings, { runtime.notifyFallbackSettingsChanged() }),
      (
        .adapterConfiguration([.agy]),
        { runtime.notifyFallbackPolicyChanged(.adapterConfiguration([.agy])) }
      ),
    ]
    for (expected, change) in changes {
      let before = reasons.count
      try change()
      XCTAssertTrue(reasons.dropFirst(before).contains(expected), "\(expected) が集約口から届く")
    }
    XCTAssertEqual(runtime.policySignals.revision, start + UInt64(reasons.count))
  }

  /// 前面 workspace と異なるカスタムコマンドを持つ workspace から呼んでも、モデル候補と利用枠の取得はどちらも
  /// 呼び出し元 workspace の実効コマンドで、利用できる CLI だけを対象に行う。
  func testListModelsFetchesModelsAndQuotaOnlyForAvailableCLIsWithCallerCommand() throws {
    let modelProvider = StubHarnessModelProbeProvider()
    let usageProvider = StubHarnessUsageProvider()
    HarnessModelProbeProviderFactory.makeOverride = { modelProvider }
    HarnessUsageProviderFactory.makeOverride = { usageProvider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    runtime.setCustomAdapterCommandProvider { _ in "front-adapter" }
    let command = "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    runtime.effectiveSettingsForWorkspace = { [workspace] id in
      var layer = SettingsLayer()
      if id == workspace {
        layer[SettingKeys.harnessAdapterCommand(for: .codex)] = command
        layer[SettingKeys.harnessAdapterCommand(for: .claude)] = "unclosed 'quote"
        layer[SettingKeys.harnessAdapterCommand(for: .agy)] = "unclosed 'quote"
      }
      return EffectiveSettings(layer)
    }
    usageProvider.outcomes.set([.codex: .loaded(pools: [], overage: nil)])

    for refresh in [false, true] {
      _ = try HarnessEngineTestSupport.awaitMain {
        try await runtime.listModels(
          HarnessListModelsInput(cli: nil, refresh: refresh), workspaceId: self.workspace,
          currentHub: nil)
      }
    }

    XCTAssertEqual(modelProvider.calls.get().map(\.kind), [.codex, .codex])
    XCTAssertEqual(modelProvider.calls.get().map(\.command), [command, command])
    XCTAssertEqual(usageProvider.calls.get().map(\.kind), [.codex, .codex])
    XCTAssertEqual(usageProvider.calls.get().map(\.command), [command, command])
  }
}
