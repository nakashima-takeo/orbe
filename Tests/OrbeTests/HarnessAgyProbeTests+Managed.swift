import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAgyProbeTests {
  private typealias Support = HarnessAdapterTestSupport

  func testManagedFailuresAndNodeRuntimePreserveResolutionPriority() throws {
    let root = TestScratch.caseDir
    let bin = root.appendingPathComponent("bin")
    let adapters = root.appendingPathComponent("adapters")
    let resolver = HarnessAdapterResolver(adaptersFolder: { adapters }, pathProvider: { bin.path })
    let settings = EffectiveSettings(SettingsLayer())
    func resolve() -> AgySubcommandResolution {
      resolver.resolveAgyModels(customCommand: nil, path: bin.path)
    }
    XCTAssertEqual(resolve(), .failed(.adapterNotInstalled(.agy)))
    XCTAssertFalse(
      resolver.inspect(for: .agy, settings: settings, installingKinds: []).answersModelProbe)
    XCTAssertTrue(
      resolver.inspect(for: .agy, settings: settings, installingKinds: [.agy]).answersModelProbe)
    try Support.makeExecutable(in: bin, name: "agy")
    try Support.seedManagedBinary(in: adapters, seed: .init(kind: .agy, mode: 0o644))
    guard case .failed(.corruptManagedAdapter(.agy, _)) = resolve() else {
      return XCTFail("実行権限のない管理導入の検出失敗")
    }
    try Support.seedManagedNPX(
      in: adapters, seed: .init(kind: .agy, runtime: .node, args: ["acp"], env: ["KEY": "node"]))
    XCTAssertEqual(resolve(), .failed(.missingNodeRuntime(.agy)))
    let node = try Support.makeExecutable(in: bin, name: "node")
    let launch = try resolver.resolveCommand(for: .agy, settings: settings)
    let entry = try XCTUnwrap(launch.arguments.first)
    guard case .command(let command) = resolve() else { return XCTFail("node の解決失敗") }
    XCTAssertEqual(command.executable, node.path)
    XCTAssertEqual(command.arguments, [entry, "models"])
    XCTAssertEqual(
      HarnessAgyUsageCommand(adapterCommand: launch)?.command.arguments, [entry, "usage", "--json"])
    XCTAssertEqual(command.environment?["KEY"], "node")

    try Support.seedManagedNPX(
      in: adapters,
      seed: .init(
        kind: .agy, binRel: "bin/agy", runtime: .direct, args: ["acp"], env: ["KEY": "direct"],
        mode: 0o755))
    let direct = try resolver.resolveCommand(for: .agy, settings: settings)
    guard case .command(let probe) = resolve() else { return XCTFail("実行ファイルの解決失敗") }
    XCTAssertEqual(probe.executable, direct.executable)
    XCTAssertEqual(probe.arguments, ["models"])
    XCTAssertEqual(probe.environment?["KEY"], "direct")
  }
}
