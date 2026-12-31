import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAgyProbeTests {
  private func resolveConversationAndProbes(
    _ resolver: HarnessAdapterResolver, custom: String?, path: String
  ) throws -> [HarnessAdapterCommand] {
    let launched = try resolver.resolveCommand(for: .agy, customCommand: custom, path: path)
    let usage = try XCTUnwrap(HarnessAgyUsageCommand(adapterCommand: launched))
    guard case .command(let models) = resolver.resolveAgyModels(customCommand: custom, path: path)
    else { throw HarnessAdapterError.adapterNotInstalled(.agy) }
    return [launched, usage.command, models]
  }

  func testResolvedExecutablesIgnorePATHAndOnlyManagedOnesDisableTheSelfUpdate() throws {
    let root = TestScratch.caseDir
    let bin = root.appendingPathComponent("bin")
    let adapters = root.appendingPathComponent("adapters")
    for name in ["agy", "node"] {
      try HarnessAdapterTestSupport.makeExecutable(in: bin, name: name)
    }
    let resolver = HarnessAdapterResolver(adaptersFolder: { adapters }, baseEnvironment: [:])
    func check(custom: String? = nil, isManaged: Bool = false, line: UInt = #line) throws {
      let commands = try ["/a", "/b"].map {
        try resolveConversationAndProbes(resolver, custom: custom, path: "\(bin.path):\($0)")
      }
      for (earlier, later) in zip(commands[0], commands[1]) {
        XCTAssertNotEqual(earlier, later, line: line)
        XCTAssertEqual(earlier.hasSameTarget(as: later), custom == nil, line: line)
        XCTAssertEqual(
          earlier.environment?["AGY_CLI_DISABLE_AUTO_UPDATE"], isManaged ? "true" : nil, line: line)
      }
    }

    try check(custom: "agy acp")
    try check()
    let env = ["AGY_CLI_DISABLE_AUTO_UPDATE": "false"]
    try HarnessAdapterTestSupport.seedManagedBinary(
      in: adapters, seed: .init(kind: .agy, args: ["acp"], env: env))
    try check(isManaged: true)
    try check(custom: "agy acp")
    for runtime in [HarnessNPXRuntime.node, .direct] {
      try HarnessAdapterTestSupport.seedManagedNPX(
        in: adapters,
        seed: .init(kind: .agy, runtime: runtime, args: ["acp"], env: env, mode: 0o755))
      try check(isManaged: true)
    }
  }

  @MainActor
  func testConfirmedQuotaIsUsedAfterAPATHChangeOnlyForResolvedExecutables() throws {
    let bin = TestScratch.caseDir.appendingPathComponent("bin")
    try HarnessAdapterTestSupport.makeExecutable(in: bin, name: "agy")
    let resolver = HarnessAdapterResolver(adaptersFolder: { nil })
    let limit = HarnessFallbackFixtures.pool("gemini", fiveHour: 100, resetsIn: nil)
    let commands: [String?] = [nil, "agy acp"]
    for custom in commands {
      let path = LockedBox("\(bin.path):/a")
      let provider = StubHarnessUsageProvider()
      provider.outcomes.set([.agy: .loaded(pools: [limit], overage: nil)])
      provider.agyAdapters.set([
        custom: try resolver.resolveCommand(for: .agy, customCommand: custom, path: path.get())
      ])
      let store = HarnessUsageStore(provider: provider)
      store.agyAdapterCommandProvider = {
        try? resolver.resolveCommand(for: .agy, customCommand: $0, path: path.get())
      }
      let refresh = store.refresh(kinds: [.agy], customAdapterCommands: [.agy: custom])
      HarnessEngineTestSupport.awaitMainVoid { await refresh.value }
      XCTAssertEqual(store.launchQuotas(agyCommand: custom)[.agy]?.pools, [limit])

      path.set("\(bin.path):/b")
      XCTAssertEqual(
        store.launchQuotas(agyCommand: custom)[.agy]?.pools, custom == nil ? [limit] : nil)
    }
  }
}
