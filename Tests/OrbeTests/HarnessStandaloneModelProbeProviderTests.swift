import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HarnessStandaloneModelProbeProviderTests: OrbeTestCase {
  private func writeScript(_ name: String, _ body: String) throws -> String {
    let url = TestScratch.caseDir.appendingPathComponent(name)
    try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return "'\(url.path)'"
  }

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
      await provider.fetchModels(
        from: .init(kind: .codex, customAdapterCommand: command))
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

  func testSessionOptionsPreservesOptionDescriptionsAndNormalizesEmpty() throws {
    let command = try writeScript(
      "options-desc.sh",
      #"""
      read -r _line
      printf '%s%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,' \
        '"agentCapabilities":{"sessionCapabilities":{"options":{}}}}}'
      read -r _line
      printf '%s%s%s%s\n' '{"jsonrpc":"2.0","id":2,"result":{"configOptions":[{"id":"model","name":"Model",' \
        '"category":"model","type":"select","currentValue":"default","options":[' \
        '{"value":"default","name":"Default","description":"Opus 4.6 · Most capable"},' \
        '{"value":"sonnet","name":"Sonnet","description":""}]}]}}'
      read -r _line
      """#)
    let provider = HarnessStandaloneModelProbeProvider(
      adapterResolver: HarnessAdapterResolver(
        adaptersFolder: { nil }, pathProvider: { "/usr/bin:/bin" }),
      pathProvider: { "/usr/bin:/bin" },
      timeout: 10)

    let outcome = try HarnessTestSupport.awaitResult {
      await provider.fetchModels(
        from: .init(kind: .claude, customAdapterCommand: command))
    }

    XCTAssertEqual(
      outcome,
      .fetched(
        choice: HarnessModelChoice(
          configId: "model", currentValue: "default",
          options: [
            HarnessACPSelectOption(
              value: "default", name: "Default", description: "Opus 4.6 · Most capable"),
            HarnessACPSelectOption(value: "sonnet", name: "Sonnet", description: nil),
          ]),
        origin: .acp))
  }

  func testFetchedModelsCarryTheirEffortsAndTheCLISettingIsReadPerModel() throws {
    let provider = HarnessStandaloneModelProbeProvider(
      adapterResolver: HarnessAdapterResolver(
        adaptersFolder: { nil }, pathProvider: { "/usr/bin:/bin" }),
      pathProvider: { "/usr/bin:/bin" },
      timeout: 10)
    for kind in [HarnessAgentKind.claude, .codex] {
      let command =
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style \(kind.rawValue) --cli-effort high"
        + " --efforts-json '\(HarnessEffortTestCase.bothModels)'"
      let query = HarnessCLIEffortQuery(
        kind: kind, model: "fake-large", cwd: TestScratch.caseDir.path,
        options: [HarnessEffortOption(value: "high", detail: nil)], recommended: nil)

      let (outcome, setting) = try HarnessTestSupport.awaitResult {
        (
          await provider.fetchModels(
            from: .init(kind: kind, customAdapterCommand: command)),
          await provider.fetchCLIEffort(
            query, customAdapterCommand: command, canLaunch: { true })
        )
      }

      guard case .fetched(_, _, let efforts) = outcome else {
        return XCTFail("\(kind): \(outcome)")
      }
      XCTAssertEqual(
        efforts.mapValues { $0.options.map(\.value) },
        [
          "fake-small": ["low", "medium", "high", "xhigh"],
          "fake-large": ["low", "medium", "high"],
        ])
      XCTAssertEqual(efforts["fake-large"]?.recommended, "medium")
      XCTAssertEqual(setting, "high")
    }
  }

  func testAgyModelsCollapsesEffortVariantsAndKeepsUnknownSuffixes() {
    let output = """
      gemini-3-pro-high\tGemini 3 Pro (high)
      gemini-3-pro-low\tGemini 3 Pro (low)
      gemini-pro-orchestrator-neon\tOrchestrator (Neon)
      claude-sonnet-4-6\tClaude Sonnet 4.6
      header-without-tab
      """

    let listing = HarnessAgyModelsParse.parse(Data(output.utf8))

    XCTAssertEqual(
      listing?.options,
      [
        HarnessACPSelectOption(value: "gemini-3-pro", name: "Gemini 3 Pro"),
        HarnessACPSelectOption(value: "gemini-pro-orchestrator-neon", name: "Orchestrator (Neon)"),
        HarnessACPSelectOption(value: "claude-sonnet-4-6", name: "Claude Sonnet 4.6"),
      ])
    XCTAssertEqual(
      listing?.efforts.mapValues { $0.options.map(\.value) },
      [
        "gemini-3-pro": ["low", "high"], "gemini-pro-orchestrator-neon": [],
        "claude-sonnet-4-6": [],
      ])
  }
}
