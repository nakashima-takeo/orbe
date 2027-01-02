import Foundation
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  func testJobRejectsReservedClaudeWeeklyPoolAfterAnotherCommandFinishes() throws {
    typealias Support = HarnessEngineTestSupport
    try Support.stageBundledOrbeMcp()
    let provider = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    let log = HarnessRequestLog()
    let runtime = harness
    defer { Support.shutdownAll(runtime.hubRegistry) }
    let command =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude --add-model default "
      + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandClaude] = command
      return EffectiveSettings(layer)
    }
    try runtime.configStore.setPoolReserved(true, kind: .claude, poolId: "seven_day_sonnet")
    func choice(_ name: String) -> HarnessModelChoice {
      .init(
        configId: "model", currentValue: "default",
        options: [.init(value: "default", name: "Default", description: name)])
    }
    provider.outcomes.set([.claude: .fetched(choice: choice("Sonnet 4.6"), origin: .acp)])
    let commit = runtime.modelProbeStore.commitModelCache
    let other = HarnessProbeSource(kind: .claude, customAdapterCommand: "other acp")
    runtime.modelProbeStore.commitModelCache = { models, origin, source, expired in
      let result = commit(models, origin, source, expired)
      _ = commit(choice("Opus 4.6"), .acp, other, [])
      return result
    }
    openRunner()
    try register(
      "named", steps: [Self.agent("a", "!say 依頼", ["cli": "claude", "model": "default"])])
    let rejected = try ended(start("named"))
    XCTAssertEqual(rejected.status, .failed)
    XCTAssertTrue(log.sent.isEmpty)
    try runtime.configStore.setPoolReserved(false, kind: .claude, poolId: "seven_day_sonnet")
    let accepted = try ended(start("named"))
    XCTAssertEqual(accepted.status, .succeeded, accepted.steps["a"]?.reason ?? "")
    XCTAssertEqual(log.sent.filter { $0 == "session/prompt" }.count, 1)
  }
}
