import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `ListModels` の応答（CLI ごとの利用可否・モデル候補・モデルに効く枠と上限到達・利用枠）を、本物のランタイムの
/// 結線と呼び出し元 workspace の設定で守る。
///
/// 壊れると何が起きるか: エージェントが別 workspace のアダプタ設定で一覧を受け取る、未取得の CLI の候補が空のまま
/// 返る、上限に達したモデルを使える扱いで子エージェントに選ぶ。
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
    XCTAssertEqual(codex["defaultModel"], .string("gpt-5.4"))
    let models = try XCTUnwrap(codex["models"]?.arrayValue)
    XCTAssertEqual(models.map { $0["id"] }, [.string("gpt-5.4"), .string("gpt-5.2")])
    XCTAssertEqual(
      models.map { $0["poolIds"] }, [.array([.string("gpt-5.4")]), .array([.string("codex")])])
    XCTAssertEqual(models.map { $0["exhausted"] }, [.bool(true), .bool(false)])
    XCTAssertEqual(codex["quota"]?["state"], .string("loaded"))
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
