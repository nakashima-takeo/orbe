import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessModelCatalog` の候補の無害化・アダプタ可否と候補の直交・ライブ優先候補解決・
/// 1 回 `pathProvider()` 制約・現在タブ親隔離を守る。
///
/// 壊れると何が起きるか: 長いモデル ID が切り詰められて別モデルを指す、アダプタ未導入時にキャッシュ候補が隠れる、
/// 現在タブ親の非 ready / 空候補で他ハブや古いキャッシュが誤表示される、
/// または 3 CLI ごとに `ShellPATH` 解決が多重実行される。
@MainActor
final class HarnessModelCatalogTests: OrbeTestCase {
  /// 121〜256 スカラーの有効 ID は原本を保持し、表示名・表示値だけを 120 スカラーへ切り詰める。
  func testSanitizeOptionsKeepsOriginalValueAndTruncatesDisplay() {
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
  }

  /// `HarnessModelCatalogResolvedOptions` の不変条件と `snapshot` の 1 回 `pathProvider()`・
  /// 固定順・直交（現在タブ親・未導入キャッシュ併存）を検証する。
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
    let layer = SettingsLayer()
    let claudeOpt = HarnessModelCatalogOption(
      value: "claude-opus-4-6", displayName: "Claude Opus 4.6", displayValue: "claude-opus-4-6")
    let codexOpt = HarnessModelCatalogOption(
      value: "gpt-5.4", displayName: "GPT-5.4", displayValue: "gpt-5.4")

    let snap = HarnessModelCatalog.snapshot(
      settings: EffectiveSettings(layer),
      adapterResolver: resolver,
      installingKinds: [],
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

    // 未導入 CLI でもキャッシュ候補を隠さず直交保持する。
    let claude = snap.entry(for: .claude)
    XCTAssertFalse(claude.isAdapterAvailable)
    XCTAssertTrue(claude.requiresAdapterSetup)
    XCTAssertFalse(claude.isUncachedAvailable)
    XCTAssertEqual(claude.optionSource, .cached)

    let codex = snap.entry(for: .codex)
    XCTAssertTrue(codex.isAdapterAvailable && !codex.isUncachedAvailable)
    XCTAssertEqual(codex.optionSource, .cached)

    let agy = snap.entry(for: .agy)
    XCTAssertTrue(agy.isAdapterAvailable && agy.isUncachedAvailable)
    XCTAssertEqual(agy.optionSource, .none)

    verifyCurrentRootIsolation(layer: layer, resolver: resolver)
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

  private func verifyCurrentRootIsolation(layer: SettingsLayer, resolver: HarnessAdapterResolver) {
    // 現在タブ親が agy（導入済み・候補空）のときは isUncachedAvailable == false になる。
    let rootAgySnap = HarnessModelCatalog.snapshot(
      settings: EffectiveSettings(layer),
      adapterResolver: resolver,
      installingKinds: [],
      resolveOptions: { _ in .empty },
      currentRootKind: .agy)
    XCTAssertTrue(rootAgySnap.entry(for: .agy).isCurrentRoot)
    XCTAssertFalse(rootAgySnap.entry(for: .agy).isUncachedAvailable, "現在タブ親は uncached 対象外")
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

  /// `resolveAgentOptions` が呼び出し元のライブ候補をキャッシュより優先し、稼働中の接続が無い CLI では
  /// キャッシュ候補を返すことを検証する。
  func testResolveAgentOptionsPrefersCallerLiveAndFallsBackToCache() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { HarnessEngineTestSupport.shutdownAll(registry) }

    registry.commitModelCache(
      kind: .claude,
      choice: HarnessModelChoice(
        configId: "model", currentValue: "cached-c",
        options: [HarnessACPSelectOption(value: "cached-c", name: "Cached Claude")]),
      origin: .acp)
    registry.commitModelCache(
      kind: .codex,
      choice: HarnessModelChoice(
        configId: "model", currentValue: "cached-x",
        options: [HarnessACPSelectOption(value: "cached-x", name: "Cached Codex")]),
      origin: .acp)

    let hub = try HarnessEngineTestSupport.awaitMain {
      try await registry.openNew(HarnessEngineTestSupport.makeOptions(kind: .claude))
    }
    let caller = hub.rootSession

    let codex = HarnessModelCatalog.resolveAgentOptions(
      for: .codex, caller: caller, hub: hub, hubRegistry: registry)
    XCTAssertEqual(codex.map(\.value), ["cached-x"])

    let claude = HarnessModelCatalog.resolveAgentOptions(
      for: .claude, caller: caller, hub: hub, hubRegistry: registry)
    XCTAssertEqual(claude.map(\.value), ["fake-small", "fake-large"])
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
