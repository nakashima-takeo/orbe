import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 3 CLI の診断（`inspectAll`）から利用できる最初の CLI を返す `resolveFirstAvailableKind(from:)` と、
/// 利用できる CLI が無いときの代表エラー `representativeError(from:)` の契約——`claude > codex > agy` の優先順・
/// 全種失敗時の非 `.adapterNotInstalled` エラー優先と、ドラフトの 1 行案内
/// （`HarnessDraftPresentation.adapterProblem`）が同じ代表エラーを出すことを守る。
///
/// 壊れると何が起きるか。フォールバック順が未設定のとき `agy` のみ導入済みの環境で起動できない。
/// 管理導入物破損や `node` 欠落の原因が `.noAdapterInstalled` で隠される。
/// ドラフトの 1 行案内と初回接続の失敗バナーが別の原因を示す。
extension HarnessAdapterResolverTests {
  private typealias AdapterSupport = HarnessAdapterTestSupport

  /// `claude > codex > agy` 順で利用できる最初を返し、全滅時は nil と非 `.adapterNotInstalled` の代表エラーを返す。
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

  /// 代表エラーは未導入より設定エラーを優先し、設定エラーどうしは `claude > codex > agy` 順の最初を返す。
  /// 設定エラーが無ければ `.noAdapterInstalled`。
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
