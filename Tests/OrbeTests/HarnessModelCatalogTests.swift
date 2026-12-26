import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessModelCatalogTests: OrbeTestCase {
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

  func testSanitizeOptionsSanitizesAndBoundsDescription() {
    let overlong = "Opus\u{202E} 4.6\n\u{0007}" + String(repeating: "d", count: 240)
    let sanitized = HarnessModelCatalog.sanitizeOptions(
      from: HarnessModelChoice(
        configId: "model", currentValue: "default",
        options: [
          HarnessACPSelectOption(value: "default", name: "Default", description: overlong),
          HarnessACPSelectOption(
            value: "blank-desc", name: "Blank", description: " \n\t\u{0000}\u{202E} "),
          HarnessACPSelectOption(value: "nil-desc", name: "Nil", description: nil),
        ]))
    XCTAssertEqual(sanitized.count, 3)
    XCTAssertEqual(sanitized[0].description?.unicodeScalars.count, 200)
    XCTAssertEqual(sanitized[0].description?.hasPrefix("Opus 4.6 d"), true)
    XCTAssertFalse(sanitized[0].description?.contains("\u{202E}") == true)
    XCTAssertFalse(sanitized[0].description?.contains("\u{0007}") == true)
    XCTAssertNil(sanitized[1].description, "制御文字や空白だけの description は nil に正規化する")
    XCTAssertNil(sanitized[2].description)
  }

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
    let rootAgySnap = HarnessModelCatalog.snapshot(
      settings: EffectiveSettings(layer),
      adapterResolver: resolver,
      installingKinds: [],
      resolveOptions: { _ in .empty },
      currentRootKind: .agy)
    XCTAssertTrue(rootAgySnap.entry(for: .agy).isCurrentRoot)
    XCTAssertFalse(rootAgySnap.entry(for: .agy).isUncachedAvailable, "現在タブ親は uncached 対象外")
  }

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

    let beforeLive = HarnessModelCatalog.resolveOptions(for: .claude, hubRegistry: registry)
    XCTAssertEqual(beforeLive.source, .cached)
    XCTAssertEqual(beforeLive.options.map(\.value), ["cached-c"])

    let hub = try HarnessEngineTestSupport.awaitMain {
      try await registry.openNew(HarnessEngineTestSupport.makeOptions(kind: .claude))
    }
    let live = HarnessModelCatalog.resolveOptions(
      for: .claude, hubRegistry: registry, currentHub: hub)
    XCTAssertEqual(live.source, .live)
    XCTAssertEqual(live.options.map(\.value), ["fake-small", "fake-large"])

    let notReadyHub = try HarnessHub.makeNew(HarnessEngineTestSupport.makeOptions(kind: .claude))
    XCTAssertEqual(notReadyHub.rootSession.process, .none)
    let isolated = HarnessModelCatalog.resolveOptions(
      for: .claude, hubRegistry: registry, currentHub: notReadyHub)
    XCTAssertEqual(isolated, .empty)

    let codexCached = HarnessModelCatalog.resolveOptions(
      for: .codex, hubRegistry: registry, currentHub: hub)
    XCTAssertEqual(codexCached.source, .cached)
    XCTAssertEqual(codexCached.options.map(\.value), ["cached-x"])
  }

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
