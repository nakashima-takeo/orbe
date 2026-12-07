import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessAdapterResolver.resolveDefaultKind(settings:)` の親 CLI 種別解決契約——
/// 明示指定固定（未導入でも他 CLI へ逃がさない）・未設定時の `claude > codex > agy` 優先順・
/// 全種失敗時の非 `.adapterNotInstalled` エラー優先を守る。
///
/// 壊れると何が起きるか。利用者が `harness-default-agent` で固定した CLI が未導入のとき別の CLI が
/// 黙って起動する。`agy` のみ導入済みの環境で事前設定なしに起動できない。管理導入物破損や `node` 欠落の原因が
/// `.adapterNotInstalled(.claude)` で隠される。
extension HarnessAdapterResolverTests {
  private typealias AdapterSupport = HarnessAdapterTestSupport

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
      try resolver.resolveDefaultKind(settings: globalSettings).get(), .agy,
      "claude 導入済みでも明示指定の agy へ固定する")
    XCTAssertThrowsError(try resolver.resolveCommand(for: .agy, settings: globalSettings)) {
      XCTAssertEqual($0 as? HarnessAdapterError, .adapterNotInstalled(.agy))
    }

    var ws = SettingsLayer()
    ws[SettingKeys.harnessDefaultAgent] = "codex"
    let merged = EffectiveSettings(global.overlaid(with: ws))
    XCTAssertEqual(
      try resolver.resolveDefaultKind(settings: merged).get(), .codex,
      "workspace 上書きが global より優先される")
  }

  /// 未設定時は `claude > codex > agy` 順で解決できた最初を返し、全滅時は非 `.adapterNotInstalled` を優先する。
  func testResolveDefaultKindPriorityOrderAndNonMissingErrorPreference() throws {
    let binDir = TestScratch.caseDir.appendingPathComponent("priority-bin", isDirectory: true)
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    let adaptersDir = try harnessAdaptersFolder()
    let resolver = HarnessAdapterResolver(pathProvider: { binDir.path })
    let empty = EffectiveSettings(SettingsLayer())

    // 1. 全種未導入 → .adapterNotInstalled(.claude)。
    if case .failure(let error) = resolver.resolveDefaultKind(settings: empty) {
      XCTAssertEqual(error, .adapterNotInstalled(.claude))
    } else {
      XCTFail("全種未導入は失敗する")
    }

    // 2. codex だけ管理導入破損・他は未導入 → 非 .adapterNotInstalled エラーを優先。
    try AdapterSupport.seedManagedBinary(in: adaptersDir, seed: .init(kind: .codex))
    let codexGen = try AdapterSupport.currentGenerationDir(for: .codex, in: adaptersDir)
    try Data("{corrupt".utf8).write(to: codexGen.appendingPathComponent("manifest.json"))
    if case .failure(let error) = resolver.resolveDefaultKind(settings: empty) {
      if case .corruptManagedAdapter(.codex, _) = error {
        // 期待どおり非 .adapterNotInstalled エラーを優先返却
      } else {
        XCTFail("非 .adapterNotInstalled エラー優先が期待される: \(error)")
      }
    } else {
      XCTFail("全種失敗は failure を返す")
    }

    // 3. agy のみ利用可能（claude 未導入・codex 破損）→ agy へ到達。
    _ = try AdapterSupport.makeExecutable(in: binDir, name: "agy")
    XCTAssertEqual(try resolver.resolveDefaultKind(settings: empty).get(), .agy)

    // 4. claude 導入後は claude > codex > agy の最優先を返す。
    _ = try AdapterSupport.makeExecutable(in: binDir, name: "claude-agent-acp")
    XCTAssertEqual(try resolver.resolveDefaultKind(settings: empty).get(), .claude)
  }
}
