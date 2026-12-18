import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `.modelName` 設定検証・永続化耐性・`HarnessModelCatalog` の 3 軸直交・
/// ライブ優先候補解決・1 回 `pathProvider()` 制約・現在タブ親隔離を守る。
///
/// 壊れると何が起きるか: 不正モデル ID の混入や 256 スカラー境界ズレで設定保存・JSON 読込が壊れる、
/// アダプタ未導入時にキャッシュ候補や既定設定が隠れる、現在タブ親の非 ready / 空候補で他ハブや
/// 古いキャッシュが誤表示される、または 3 CLI ごとに `ShellPATH` 解決が多重実行される。
@MainActor
final class HarnessModelCatalogTests: OrbeTestCase {
  /// `.modelName` の 1〜256 スカラー境界受理・禁止文字/超過拒否・`null` 解除・
  /// ディスク手編集の 1 キー脱落耐性・CLI 別 WS 継承・120 スカラー超 ID の原本保持を検証する。
  func testModelNameValidationPersistenceAndWorkspaceOverlay() throws {
    let exactMax = String(repeating: "m", count: HarnessCatalogIdentifier.maxModelScalars)
    let overMax = exactMax + "x"
    for kind in HarnessAgentKind.allCases {
      let key = "harness-default-model-\(kind.rawValue)"
      XCTAssertEqual(
        SettingChange(key: key, jsonValue: "claude-opus-4-6"),
        SettingChange(SettingKeys.harnessDefaultModel(for: kind), "claude-opus-4-6"))
      XCTAssertEqual(
        SettingChange(key: key, jsonValue: exactMax),
        SettingChange(SettingKeys.harnessDefaultModel(for: kind), exactMax),
        "\(key): 上限 256 スカラーちょうどを受理する")
      XCTAssertEqual(
        SettingChange(key: key, jsonValue: NSNull()),
        SettingChange(SettingKeys.harnessDefaultModel(for: kind), nil))
      for invalid in [
        "", " leading", "trailing ", "a\nb", "a\0b", "a\u{0007}b", "bad\u{202E}id",
        "bad\u{200B}id", "bad\u{00A0}id", overMax,
      ] {
        XCTAssertNil(SettingChange(key: key, jsonValue: invalid), "\(key) rejects \(invalid)")
      }
      XCTAssertNil(SettingChange(key: key, jsonValue: 123))
    }

    let rawJSON = """
      {
        "harness-default-model-claude": "claude-opus-4-6",
        "harness-default-model-codex": "bad\\u202Emodel",
        "harness-default-model-agy": "\(overMax)"
      }
      """
    let decoded = try JSONDecoder().decode(SettingsLayer.self, from: Data(rawJSON.utf8))
    XCTAssertEqual(decoded[SettingKeys.harnessDefaultModelClaude], "claude-opus-4-6")
    XCTAssertNil(decoded[SettingKeys.harnessDefaultModelCodex], "禁止文字は 1 キーのみ脱落")
    XCTAssertNil(decoded[SettingKeys.harnessDefaultModelAgy], "256 スカラー超過は 1 キーのみ脱落")

    // 121〜256 スカラーの有効 ID は原本 value を保持しつつ displayValue/displayName のみ 120 へ無害化切り詰めする。
    let longValid = String(repeating: "a", count: 140)
    let sanitized = HarnessModelCatalog.sanitizeOptions(
      from: HarnessModelChoice(
        configId: "model", currentValue: longValid,
        options: [
          HarnessACPSelectOption(value: longValid, name: String(repeating: "N", count: 150))
        ]
      ))
    XCTAssertEqual(sanitized.count, 1)
    XCTAssertEqual(sanitized[0].value, longValid, "原本モデル ID は切り詰めず保持する")
    XCTAssertEqual(sanitized[0].displayValue.unicodeScalars.count, 120)
    XCTAssertEqual(sanitized[0].displayName.unicodeScalars.count, 120)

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

  /// `HarnessModelCatalogResolvedOptions` の不変条件と `snapshot` の 1 回 `pathProvider()`・
  /// 固定順・3 軸直交（現在タブ親・未導入キャッシュ併存・明示/自動既定 CLI）を検証する。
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

    let (resolver, callBox) = try makeCountingResolver(executables: ["codex-acp", "agy"])
    var layer = SettingsLayer()
    layer[SettingKeys.harnessDefaultModelClaude] = "claude-opus-4-6"
    layer[SettingKeys.harnessDefaultModelCodex] = "gpt-5.4"
    let claudeOpt = HarnessModelCatalogOption(
      value: "claude-opus-4-6", displayName: "Claude Opus 4.6", displayValue: "claude-opus-4-6")
    let codexOpt = HarnessModelCatalogOption(
      value: "gpt-5.4", displayName: "GPT-5.4", displayValue: "gpt-5.4")

    let snap = HarnessModelCatalog.snapshot(
      settings: EffectiveSettings(layer),
      adapterResolver: resolver,
      resolveOptions: { kind in
        switch kind {
        case .claude: HarnessModelCatalogResolvedOptions(source: .cached, options: [claudeOpt])
        case .codex: HarnessModelCatalogResolvedOptions(source: .cached, options: [codexOpt])
        case .agy: .empty
        }
      },
      currentRootKind: nil
    )

    XCTAssertEqual(callBox.count, 1, "3 CLI 全体で pathProvider() は 1 回だけ呼ぶ")
    XCTAssertEqual(snap.entries.map(\.kind), [.claude, .codex, .agy], "claude/codex/agy 固定順")
    XCTAssertNil(snap.configuredDefaultAgent)
    XCTAssertEqual(snap.resolvedDefaultAgent, .codex, "自動時は利用可能な先頭 CLI を採用")

    // 未導入 CLI でもキャッシュ候補と既定モデルを隠さず直交保持する。
    let claude = snap.entry(for: .claude)
    XCTAssertFalse(claude.isAdapterAvailable)
    XCTAssertTrue(claude.requiresAdapterSetup)
    XCTAssertFalse(claude.isUncachedAvailable)
    XCTAssertEqual(claude.optionSource, .cached)
    XCTAssertEqual(claude.defaultModel, "claude-opus-4-6")
    XCTAssertFalse(claude.isDefaultAgent)

    let codex = snap.entry(for: .codex)
    XCTAssertTrue(codex.isAdapterAvailable && codex.isDefaultAgent && !codex.isUncachedAvailable)
    XCTAssertEqual(codex.optionSource, .cached)
    XCTAssertEqual(codex.defaultModel, "gpt-5.4")

    let agy = snap.entry(for: .agy)
    XCTAssertTrue(agy.isAdapterAvailable && agy.isUncachedAvailable)
    XCTAssertEqual(agy.optionSource, .none)

    verifyCurrentRootAndDefaultAgentResolution(
      layer: layer, resolver: resolver, codexStatus: codex.adapterStatus)
  }

  private func makeCountingResolver(executables: [String]) throws -> (
    HarnessAdapterResolver, PathCounter
  ) {
    let root = TestScratch.caseDir.appendingPathComponent(
      "catalog-snap-\(UUID().uuidString)", isDirectory: true)
    let adaptersDir = root.appendingPathComponent("adapters", isDirectory: true)
    let pathDir = root.appendingPathComponent("bin", isDirectory: true)
    try FileManager.default.createDirectory(at: adaptersDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: pathDir, withIntermediateDirectories: true)
    for name in executables {
      _ = try HarnessAdapterTestSupport.makeExecutable(in: pathDir, name: name)
    }
    let callBox = PathCounter()
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { adaptersDir },
      pathProvider: {
        callBox.increment()
        return pathDir.path
      })
    return (resolver, callBox)
  }

  private func verifyCurrentRootAndDefaultAgentResolution(
    layer: SettingsLayer,
    resolver: HarnessAdapterResolver,
    codexStatus: HarnessAdapterStatus
  ) {
    // 現在タブ親が agy（導入済み・候補空）のときは isUncachedAvailable == false になる。
    let rootAgySnap = HarnessModelCatalog.snapshot(
      settings: EffectiveSettings(layer),
      adapterResolver: resolver,
      resolveOptions: { _ in .empty },
      currentRootKind: .agy)
    XCTAssertTrue(rootAgySnap.entry(for: .agy).isCurrentRoot)
    XCTAssertFalse(rootAgySnap.entry(for: .agy).isUncachedAvailable, "現在タブ親は uncached 対象外")

    // 明示既定 CLI は未導入でも resolvedDefaultAgent / isDefaultAgent へ反映され、全未導入＋自動は nil。
    var explicitLayer = SettingsLayer()
    explicitLayer[SettingKeys.harnessDefaultAgent] = HarnessAgentKind.claude.rawValue
    let explicitSnap = HarnessModelCatalog.build(
      settings: EffectiveSettings(explicitLayer),
      adapterStatuses: [.codex: codexStatus],
      resolvedOptions: [:])
    XCTAssertEqual(explicitSnap.configuredDefaultAgent, .claude)
    XCTAssertEqual(explicitSnap.resolvedDefaultAgent, .claude)
    XCTAssertTrue(explicitSnap.entry(for: .claude).isDefaultAgent)
    XCTAssertFalse(explicitSnap.entry(for: .codex).isDefaultAgent)

    let noneAvailSnap = HarnessModelCatalog.build(
      settings: EffectiveSettings(SettingsLayer()),
      adapterStatuses: [:],
      resolvedOptions: [:])
    XCTAssertNil(noneAvailSnap.configuredDefaultAgent)
    XCTAssertNil(noneAvailSnap.resolvedDefaultAgent)
    XCTAssertTrue(noneAvailSnap.entries.allSatisfy { !$0.isDefaultAgent })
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
    registry.commitModelCache(kind: .claude, choice: cachedClaude, origin: .acp)
    registry.commitModelCache(kind: .codex, choice: cachedCodex, origin: .acp)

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
