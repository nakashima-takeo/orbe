import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 未接続の CLI からのモデル候補の読み取り（`claude` / `codex` の `session/options` 交換、`agy models` の一覧）を守る。
///
/// 壊れると何が起きるか: 応答の前に通知を送るアダプタ（`claude` の認証状態通知など）で候補を取れない。`agy models` の
/// effort 別の行が別モデルとして並ぶ、または ACP 接続のモデル ID と食い違って切り替えに使えない。
final class HarnessStandaloneModelProbeProviderTests: OrbeTestCase {
  private func writeScript(_ name: String, _ body: String) throws -> String {
    let url = TestScratch.caseDir.appendingPathComponent(name)
    try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return "'\(url.path)'"
  }

  /// 応答の前に届く通知と、別の要求への応答を読み飛ばし、`session/options` のモデル候補と現在モデルを読む。
  func testSessionOptionsSkipsNotificationsAndUnrelatedResponses() throws {
    let command = try writeScript(
      "options.sh",
      #"""
      read -r _line
      printf '%s\n' '{"jsonrpc":"2.0","method":"_auth/status_update","params":{"status":"ok"}}'
      printf '%s\n' '{"jsonrpc":"2.0","id":99,"result":{}}'
      printf '%s%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,' \
        '"agentCapabilities":{"sessionCapabilities":{"options":{}}}}}'
      read -r _line
      printf '%s\n' '{"jsonrpc":"2.0","method":"auth/status_update","params":{}}'
      printf '%s%s%s\n' '{"jsonrpc":"2.0","id":2,"result":{"configOptions":[{"id":"model","name":"Model",' \
        '"category":"model","type":"select","currentValue":"gpt-5.4","options":[' \
        '{"value":"gpt-5.4","name":"GPT-5.4"},{"value":"gpt-5.2","name":"GPT-5.2"}]}]}}'
      read -r _line
      """#)
    let provider = HarnessStandaloneModelProbeProvider(
      adapterResolver: HarnessAdapterResolver(
        adaptersFolder: { nil }, pathProvider: { "/usr/bin:/bin" }),
      pathProvider: { "/usr/bin:/bin" },
      timeout: 10)

    let outcome = try HarnessTestSupport.awaitResult {
      await provider.fetchModels(for: .codex, customAdapterCommand: command)
    }

    XCTAssertEqual(
      outcome,
      .fetched(
        choice: HarnessModelChoice(
          configId: "model", currentValue: "gpt-5.4",
          options: [
            HarnessACPSelectOption(value: "gpt-5.4", name: "GPT-5.4"),
            HarnessACPSelectOption(value: "gpt-5.2", name: "GPT-5.2"),
          ]),
        origin: .acp))
  }

  /// `agy models` の effort 別の行は effort 接尾辞を除いたファミリ ID 1 つへまとめ、未知の接尾辞は除かない。
  func testAgyModelsCollapsesEffortVariantsAndKeepsUnknownSuffixes() {
    let output = """
      gemini-3-pro-high\tGemini 3 Pro (high)
      gemini-3-pro-low\tGemini 3 Pro (low)
      gemini-pro-orchestrator-neon\tOrchestrator (Neon)
      claude-sonnet-4-6\tClaude Sonnet 4.6
      header-without-tab
      """

    XCTAssertEqual(
      HarnessAgyModelsParse.parse(Data(output.utf8)),
      [
        HarnessACPSelectOption(value: "gemini-3-pro", name: "Gemini 3 Pro"),
        HarnessACPSelectOption(value: "gemini-pro-orchestrator-neon", name: "Orchestrator (Neon)"),
        HarnessACPSelectOption(value: "claude-sonnet-4-6", name: "Claude Sonnet 4.6"),
      ])
  }
}
