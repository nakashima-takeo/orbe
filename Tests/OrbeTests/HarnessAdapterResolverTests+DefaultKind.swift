import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 3 CLI の診断（`inspectAll`）から既定 CLI を解決する `resolveDefaultKind(from:settings:)` と、
/// 利用できる CLI が無いときの代表エラー `representativeError(from:)` の契約——明示指定固定（未導入でも
/// 他 CLI へ逃がさない）・未設定時の `claude > codex > agy` 優先順・全種失敗時の非 `.adapterNotInstalled`
/// エラー優先と、ドラフトの 1 行案内（`HarnessDraftPresentation.adapterProblem`）が同じ代表エラーを出すことを守る。
///
/// 壊れると何が起きるか。利用者が `harness-default-agent` で固定した CLI が未導入のとき別の CLI が
/// 黙って起動する。`agy` のみ導入済みの環境で事前設定なしに起動できない。管理導入物破損や `node` 欠落の原因が
/// `.noAdapterInstalled` で隠される。ドラフトの 1 行案内と初回接続の失敗バナーが別の原因を示す。
extension HarnessAdapterResolverTests {
  private typealias AdapterSupport = HarnessAdapterTestSupport

  private func resolveDefaultKind(
    _ resolver: HarnessAdapterResolver,
    settings: EffectiveSettings
  ) -> Result<HarnessAgentKind, HarnessAdapterError> {
    HarnessAdapterResolver.resolveDefaultKind(
      from: resolver.inspectAll(settings: settings), settings: settings)
  }

  /// `harness-default-agent` 明示時は未導入でも他 CLI へフォールバックせず固定し、WS 上書きが global に勝つ。
  func testResolveDefaultKindHonorsExplicitSettingWithoutFallback() throws {
    let binDir = TestScratch.caseDir.appendingPathComponent("explicit-bin", isDirectory: true)
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    _ = try AdapterSupport.makeExecutable(in: binDir, name: "claude-agent-acp")
    let resolver = HarnessAdapterResolver(pathProvider: { binDir.path })

    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultAgent] = "agy"
    let globalSettings = EffectiveSettings(global)
    XCTAssertEqual(
      try resolveDefaultKind(resolver, settings: globalSettings).get(), .agy,
      "claude 導入済みでも明示指定の agy へ固定する")
    XCTAssertThrowsError(try resolver.resolveCommand(for: .agy, settings: globalSettings)) {
      XCTAssertEqual($0 as? HarnessAdapterError, .adapterNotInstalled(.agy))
    }

    var ws = SettingsLayer()
    ws[SettingKeys.harnessDefaultAgent] = "codex"
    let merged = EffectiveSettings(global.overlaid(with: ws))
    XCTAssertEqual(
      try resolveDefaultKind(resolver, settings: merged).get(), .codex,
      "workspace 上書きが global より優先される")
  }

  /// 未設定時は `claude > codex > agy` 順で解決できた最初を返し、全滅時は非 `.adapterNotInstalled` を優先する。
  func testResolveDefaultKindPriorityOrderAndNonMissingErrorPreference() throws {
    let binDir = TestScratch.caseDir.appendingPathComponent("priority-bin", isDirectory: true)
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    let adaptersDir = try harnessAdaptersFolder()
    let resolver = HarnessAdapterResolver(pathProvider: { binDir.path })
    let empty = EffectiveSettings(SettingsLayer())

    // 1. 全種未導入 → .noAdapterInstalled。
    if case .failure(let error) = resolveDefaultKind(resolver, settings: empty) {
      XCTAssertEqual(error, .noAdapterInstalled)
    } else {
      XCTFail("全種未導入は失敗する")
    }

    // 2. codex だけ管理導入破損・他は未導入 → 非 .adapterNotInstalled エラーを優先し、
    //    ドラフトの 1 行案内も同じ代表エラーを示す。
    try AdapterSupport.seedManagedBinary(in: adaptersDir, seed: .init(kind: .codex))
    let codexGen = try AdapterSupport.currentGenerationDir(for: .codex, in: adaptersDir)
    try Data("{corrupt".utf8).write(to: codexGen.appendingPathComponent("manifest.json"))
    let corruptStatuses = resolver.inspectAll(settings: empty)
    if case .failure(let error) = resolveDefaultKind(resolver, settings: empty) {
      if case .corruptManagedAdapter(.codex, _) = error {
        XCTAssertEqual(
          HarnessDraftPresentation.adapterProblem(kind: nil, statuses: corruptStatuses), error,
          "未選択時の 1 行案内は既定 CLI の解決失敗と同じ代表エラー")
      } else {
        XCTFail("非 .adapterNotInstalled エラー優先が期待される: \(error)")
      }
    } else {
      XCTFail("全種失敗は failure を返す")
    }

    // 3. agy のみ利用可能（claude 未導入・codex 破損）→ agy へ到達。
    _ = try AdapterSupport.makeExecutable(in: binDir, name: "agy")
    XCTAssertEqual(try resolveDefaultKind(resolver, settings: empty).get(), .agy)

    // 4. claude 導入後は claude > codex > agy の最優先を返す。
    _ = try AdapterSupport.makeExecutable(in: binDir, name: "claude-agent-acp")
    XCTAssertEqual(try resolveDefaultKind(resolver, settings: empty).get(), .claude)
  }

  /// 代表エラーは未導入より設定エラーを優先し、設定エラーどうしは `claude > codex > agy` 順の最初を返す。
  /// 設定エラーが無ければ `.noAdapterInstalled`。
  func testRepresentativeErrorPrefersFirstSetupErrorInKindOrder() {
    func status(_ kind: HarnessAgentKind, _ error: HarnessAdapterError?) -> HarnessAdapterStatus {
      HarnessAdapterStatus(
        kind: kind, customCommand: nil, managedState: .notInstalled, detectedPath: nil,
        nodeToolchain: HarnessNodeToolchain(node: nil, npm: nil), activeSource: nil,
        updateState: nil,
        resolutionError: error)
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
    XCTAssertEqual(
      HarnessAdapterResolver.resolveDefaultKind(
        from: mixed, settings: EffectiveSettings(SettingsLayer())),
      .failure(.missingNodeRuntime(.codex)))
  }
}
