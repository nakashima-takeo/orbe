import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `.modelName` 設定検証・永続化耐性・`HarnessModelCatalog` の 3 軸直交・
/// ライブ優先候補解決・1 回 `pathProvider()` 制約を守るコア単体テスト。
@MainActor
final class HarnessModelCatalogTests: OrbeTestCase {
  /// `.modelName` の保存検証・null 解除・ディスク手編集の 1 キー脱落耐性・CLI 別 WS 継承を検証する。
  func testModelNameValidationPersistenceAndWorkspaceOverlay() throws {
    for kind in HarnessAgentKind.allCases {
      let key = "harness-default-model-\(kind.rawValue)"
      XCTAssertEqual(
        SettingChange(key: key, jsonValue: "claude-opus-4-6"),
        SettingChange(SettingKeys.harnessDefaultModel(for: kind), "claude-opus-4-6"))
      XCTAssertEqual(
        SettingChange(key: key, jsonValue: NSNull()),
        SettingChange(SettingKeys.harnessDefaultModel(for: kind), nil))
      for invalid in [
        "", " leading", "trailing ", "a\nb", "bad\u{202E}id", "bad\u{200B}id",
        "bad\u{00A0}id", String(repeating: "x", count: 257),
      ] {
        XCTAssertNil(SettingChange(key: key, jsonValue: invalid), "\(key) rejects \(invalid)")
      }
      XCTAssertNil(SettingChange(key: key, jsonValue: 123))
    }

    let rawJSON = """
      {
        "harness-default-model-claude": "claude-opus-4-6",
        "harness-default-model-codex": "bad\\u202Emodel",
        "harness-default-model-agy": "   "
      }
      """
    let decoded = try JSONDecoder().decode(SettingsLayer.self, from: Data(rawJSON.utf8))
    XCTAssertEqual(decoded[SettingKeys.harnessDefaultModelClaude], "claude-opus-4-6")
    XCTAssertNil(decoded[SettingKeys.harnessDefaultModelCodex], "不正値は 1 キーのみ脱落")
    XCTAssertNil(decoded[SettingKeys.harnessDefaultModelAgy], "空白のみは 1 キーのみ脱落")

    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultModelClaude] = "claude-sonnet-4-5"
    global[SettingKeys.harnessDefaultModelCodex] = "gpt-5.4"
    var ws = SettingsLayer()
    ws[SettingKeys.harnessDefaultModelClaude] = "claude-opus-4-6"
    let effective = EffectiveSettings(global.overlaid(with: ws))
    XCTAssertEqual(
      effective.harnessDefaultModels,
      [.claude: "claude-opus-4-6", .codex: "gpt-5.4"],
      "1 CLI の WS 上書きが他 CLI の global 継承を壊さない")
  }

  /// `HarnessModelCatalogResolvedOptions` の不変条件と `snapshot` の 1 回 `pathProvider()`・3 軸直交を検証する。
  func testSnapshotPathProviderOnceAndOrthogonalAxes() throws {
    XCTAssertEqual(
      HarnessModelCatalogResolvedOptions(source: .live, options: []), .empty,
      "空配列は .none へ正規化される")
    XCTAssertEqual(
      HarnessModelCatalogResolvedOptions(
        source: .none,
        options: [HarnessModelCatalogOption(value: "m1", displayName: "M1", displayValue: "m1")]),
      .empty,
      ".none は空配列へ正規化される")

    let root = TestScratch.caseDir.appendingPathComponent(
      "catalog-snap-\(UUID().uuidString)", isDirectory: true)
    let adaptersDir = root.appendingPathComponent("adapters", isDirectory: true)
    let pathDir = root.appendingPathComponent("bin", isDirectory: true)
    try FileManager.default.createDirectory(at: adaptersDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: pathDir, withIntermediateDirectories: true)
    _ = try HarnessAdapterTestSupport.makeExecutable(in: pathDir, name: "codex-acp")
    _ = try HarnessAdapterTestSupport.makeExecutable(in: pathDir, name: "agy")

    let callBox = PathCounter()
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { adaptersDir },
      pathProvider: {
        callBox.increment()
        return pathDir.path
      }
    )

    var layer = SettingsLayer()
    layer[SettingKeys.harnessDefaultModelCodex] = "gpt-5.4"
    let codexOpt = HarnessModelCatalogOption(
      value: "gpt-5.4", displayName: "GPT-5.4", displayValue: "gpt-5.4")

    let snap = HarnessModelCatalog.snapshot(
      settings: EffectiveSettings(layer),
      adapterResolver: resolver,
      resolveOptions: { kind in
        kind == .codex
          ? HarnessModelCatalogResolvedOptions(source: .cached, options: [codexOpt]) : .empty
      },
      currentRootKind: nil
    )

    XCTAssertEqual(callBox.count, 1, "3 CLI 全体で pathProvider() は 1 回だけ呼ぶ")
    XCTAssertNil(snap.configuredDefaultAgent)
    XCTAssertEqual(snap.resolvedDefaultAgent, .codex, "自動時は利用可能な先頭 CLI を採用")

    let claude = snap.entry(for: .claude)
    XCTAssertFalse(claude.isAdapterAvailable)
    XCTAssertTrue(claude.requiresAdapterSetup)
    XCTAssertFalse(claude.isUncachedAvailable)
    XCTAssertFalse(claude.isDefaultAgent)

    let codex = snap.entry(for: .codex)
    XCTAssertTrue(codex.isAdapterAvailable)
    XCTAssertEqual(codex.optionSource, .cached)
    XCTAssertEqual(codex.defaultModel, "gpt-5.4")
    XCTAssertTrue(codex.isDefaultAgent)
    XCTAssertFalse(codex.isUncachedAvailable, "キャッシュありは uncached ではない")

    let agy = snap.entry(for: .agy)
    XCTAssertTrue(agy.isAdapterAvailable)
    XCTAssertEqual(agy.optionSource, .none)
    XCTAssertTrue(agy.isUncachedAvailable, "導入済み・候補空・非現在親のみ uncached")
  }

  /// `resolveOptions` が現在タブ親の隔離（非 ready / 空候補で他ハブ・キャッシュへ落とさない）と
  /// ライブ優先・キャッシュ補完を守ることを検証する。
  func testResolveOptionsPrioritizesLiveAndIsolatesCurrentRoot() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { HarnessEngineTestSupport.shutdownAll(registry) }

    let cachedClaude = HarnessModelChoice(
      configId: "model", currentValue: "cached-c",
      options: [HarnessACPSelectOption(value: "cached-c", name: "Cached Claude")])
    let cachedCodex = HarnessModelChoice(
      configId: "model", currentValue: "cached-x",
      options: [HarnessACPSelectOption(value: "cached-x", name: "Cached Codex")])
    registry.updateModelCache(kind: .claude, choice: cachedClaude)
    registry.updateModelCache(kind: .codex, choice: cachedCodex)

    // 稼働中ハブなし: キャッシュ候補が返る。
    let beforeLive = HarnessModelCatalog.resolveOptions(for: .claude, hubRegistry: registry)
    XCTAssertEqual(beforeLive.source, .cached)
    XCTAssertEqual(beforeLive.options.map(\.value), ["cached-c"])

    // 実プロセスで claude ハブを起動するとライブ候補がキャッシュより優先される。
    let hub = try HarnessEngineTestSupport.awaitMain {
      try await registry.openNew(HarnessEngineTestSupport.makeOptions(kind: .claude))
    }
    let live = HarnessModelCatalog.resolveOptions(
      for: .claude, hubRegistry: registry, currentHub: hub)
    XCTAssertEqual(live.source, .live)
    XCTAssertEqual(live.options.map(\.value), ["fake-small", "fake-large"])

    // 現在タブ親が非 .ready の間は他ハブや model_caches へすり抜けさせず .empty を返す。
    let notReadyHub = try HarnessHub.makeNew(HarnessEngineTestSupport.makeOptions(kind: .claude))
    XCTAssertEqual(notReadyHub.rootSession.process, .none)
    let isolated = HarnessModelCatalog.resolveOptions(
      for: .claude, hubRegistry: registry, currentHub: notReadyHub)
    XCTAssertEqual(isolated, .empty)

    // 非現在親の codex はキャッシュへフォールバックする。
    let codexCached = HarnessModelCatalog.resolveOptions(
      for: .codex, hubRegistry: registry, currentHub: hub)
    XCTAssertEqual(codexCached.source, .cached)
    XCTAssertEqual(codexCached.options.map(\.value), ["cached-x"])
  }
}

private final class PathCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0

  var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return value
  }

  func increment() {
    lock.lock()
    value += 1
    lock.unlock()
  }
}
