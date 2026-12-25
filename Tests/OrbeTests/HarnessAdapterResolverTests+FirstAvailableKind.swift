import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAdapterResolverTests {
  private typealias AdapterSupport = HarnessAdapterTestSupport

  func testResolveFirstAvailableKindPriorityOrderAndNonMissingErrorPreference() throws {
    let binDir = TestScratch.caseDir.appendingPathComponent("priority-bin", isDirectory: true)
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    let adaptersDir = try harnessAdaptersFolder()
    let resolver = HarnessAdapterResolver(pathProvider: { binDir.path })
    let empty = EffectiveSettings(SettingsLayer())

    let missingStatuses = resolver.inspectAll(settings: empty, installingKinds: [])
    XCTAssertNil(HarnessAdapterResolver.resolveFirstAvailableKind(from: missingStatuses))
    XCTAssertEqual(
      HarnessAdapterResolver.representativeError(from: missingStatuses), .noAdapterInstalled)

    try AdapterSupport.seedManagedBinary(in: adaptersDir, seed: .init(kind: .codex))
    let codexGen = try AdapterSupport.currentGenerationDir(for: .codex, in: adaptersDir)
    try Data("{corrupt".utf8).write(to: codexGen.appendingPathComponent("manifest.json"))
    let corruptStatuses = resolver.inspectAll(settings: empty, installingKinds: [])
    XCTAssertNil(HarnessAdapterResolver.resolveFirstAvailableKind(from: corruptStatuses))
    let error = HarnessAdapterResolver.representativeError(from: corruptStatuses)
    guard case .corruptManagedAdapter(.codex, _) = error else {
      return XCTFail("非 .adapterNotInstalled エラー優先が期待される: \(error)")
    }
    XCTAssertEqual(
      HarnessDraftPresentation.adapterProblem(kind: nil, statuses: corruptStatuses), error,
      "未選択時の 1 行案内は代表エラーと同じ")

    _ = try AdapterSupport.makeExecutable(in: binDir, name: "agy")
    XCTAssertEqual(
      HarnessAdapterResolver.resolveFirstAvailableKind(
        from: resolver.inspectAll(settings: empty, installingKinds: [])), .agy)

    _ = try AdapterSupport.makeExecutable(in: binDir, name: "claude-agent-acp")
    XCTAssertEqual(
      HarnessAdapterResolver.resolveFirstAvailableKind(
        from: resolver.inspectAll(settings: empty, installingKinds: [])), .claude)
  }

  func testRepresentativeErrorPrefersFirstSetupErrorInKindOrder() {
    func status(_ kind: HarnessAgentKind, _ error: HarnessAdapterError) -> HarnessAdapterStatus {
      HarnessAdapterStatus(
        kind: kind, customCommand: nil, managedState: .notInstalled, detectedPath: nil,
        nodeToolchain: HarnessNodeToolchain(node: nil, npm: nil), resolution: .failed(error),
        updateState: nil)
    }
    let missing: [HarnessAgentKind: HarnessAdapterStatus] = [
      .claude: status(.claude, .adapterNotInstalled(.claude)),
      .codex: status(.codex, .adapterNotInstalled(.codex)),
      .agy: status(.agy, .adapterNotInstalled(.agy)),
    ]
    XCTAssertEqual(HarnessAdapterResolver.representativeError(from: missing), .noAdapterInstalled)
    XCTAssertEqual(HarnessAdapterResolver.representativeError(from: [:]), .noAdapterInstalled)

    var mixed = missing
    mixed[.codex] = status(.codex, .missingNodeRuntime(.codex))
    mixed[.agy] = status(.agy, .invalidCustomCommand(.agy, "x"))
    XCTAssertEqual(
      HarnessAdapterResolver.representativeError(from: mixed), .missingNodeRuntime(.codex),
      "未導入の claude を飛ばし、設定エラーのうち優先順で最初の codex を返す")
    XCTAssertNil(HarnessAdapterResolver.resolveFirstAvailableKind(from: mixed))
  }
}
