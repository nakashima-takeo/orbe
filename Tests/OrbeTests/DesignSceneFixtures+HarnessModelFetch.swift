import Foundation
import OrbeTestSupport

@testable import Orbe

/// 呼び出しを記録し、呼ぶたびに `gates` の先頭で止まり、`outcomes` の結果を返すモデル候補プロバイダ。
final class StubHarnessModelProbeProvider: HarnessModelProbeProvider, @unchecked Sendable {
  let outcomes = LockedBox<[HarnessAgentKind: HarnessModelProbeOutcome]>([:])
  let gates = LockedBox<[AsyncGate]>([])
  let calls = LockedBox<[(kind: HarnessAgentKind, command: String?)]>([])

  func fetchModels(
    for kind: HarnessAgentKind,
    customAdapterCommand: String?
  ) async -> HarnessModelProbeOutcome {
    calls.mutate { $0.append((kind, customAdapterCommand)) }
    let gate = gates.mutate { $0.isEmpty ? nil : $0.removeFirst() }
    if let gate, await !gate.wait() { return .failed("取得を取り消しました。") }
    return outcomes.get()[kind] ?? .unavailable("未対応です。")
  }

  func signalImmediateStopAll() {}
}

/// `⌘M` のモデル候補取得と利用枠の積評価の見本。`claude` は現在の親（Opus 週間枠だけ上限）、`codex` は未取得、
/// `agy` は Gemini 枠と Claude & GPT 枠の 2 プールに分かれるキャッシュ候補。取得の結果は候補一覧へ書き戻す。
@MainActor
final class HarnessModelFetchScene {
  let usageStore: HarnessUsageStore
  let probeStore: HarnessModelProbeStore
  let provider = StubHarnessModelProbeProvider()
  let stream: HarnessStreamModel
  /// 本番の `HarnessRuntime` と同じく、利用枠の変化を判定材料の変更リビジョンへ集約する。
  let policySignals = HarnessFallbackPolicySignals()
  var parentHandoffBlocker: HarnessParentHandoffBlocker?
  private(set) var palette: HarnessModelPaletteModel!
  private var options: [HarnessAgentKind: HarnessModelCatalogResolvedOptions]

  static let minute: TimeInterval = 60
  static let hour: TimeInterval = 3_600
  static let day: TimeInterval = 86_400

  init() {
    options = [
      .claude: DesignSceneFixtures.harnessCatalogOptions([
        "claude-opus-4-7", "claude-sonnet-4-6", "claude-haiku-4-5",
      ]),
      .codex: .empty,
      .agy: HarnessModelCatalogResolvedOptions(
        source: .cached,
        options: ["gemini-3-pro", "gemini-3-flash", "claude-sonnet-4-6"].map {
          HarnessModelCatalogOption(value: $0, displayName: $0, displayValue: $0)
        }),
    ]
    usageStore = Self.makeUsageStore()
    probeStore = HarnessModelProbeStore(provider: provider)
    stream = DesignSceneFixtures.harnessUsageStreamModel(usageStore: usageStore)
    _ = usageStore.addChangeObserver { [policySignals] _ in policySignals.bump() }
    probeStore.cachedModelChoice = { [weak self] kind in
      guard let entry = self?.options[kind], entry.source == .cached, !entry.options.isEmpty else {
        return nil
      }
      return HarnessModelChoice(
        configId: "model",
        currentValue: entry.currentModel ?? "",
        options: entry.options.map {
          HarnessACPSelectOption(value: $0.value, name: $0.displayName)
        })
    }
    probeStore.commitModelCache = { [weak self] kind, choice, _ in
      self?.options[kind] = HarnessModelCatalogResolvedOptions(source: .cached, choice: choice)
      return .saved
    }
    palette = HarnessModelPaletteModel(
      workspaceId: UUID(), tabId: 1, target: makeTarget(),
      localization: LocalizationStore(language: .ja))
  }

  /// `claude` の 5 時間枠を上限到達（残り 42 分）にし、`agy` の Claude & GPT 枠も週間上限にする。
  func exhaustPlans() {
    usageStore.handleSignal(
      .claudeRateLimitReceived(
        HarnessACPClaudeRateLimit(
          rateLimitType: "five_hour", status: .exceeded, utilization: 1,
          resetsAt: designOpenedAt.addingTimeInterval(42 * Self.minute))))
    usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "claude-sonnet-4-6",
        detail: HarnessTurnQuotaExceeded(
          poolId: "claude-gpt", meterId: nil,
          resetsAt: designOpenedAt.addingTimeInterval(Self.hour + 12 * Self.minute),
          rateLimit: nil,
          source: .acpError)))
  }

  func clearOptions(for kind: HarnessAgentKind) {
    options[kind] = .empty
  }

  func makePalette(language: Language) -> HarnessModelPaletteModel {
    HarnessModelPaletteModel(
      workspaceId: UUID(), tabId: 1, target: makeTarget(),
      localization: LocalizationStore(language: language))!
  }

  /// 取得を始め、取得中になるまで待って一覧へ反映する。
  func beginFetch(_ kind: HarnessAgentKind, force: Bool) {
    palette.fetchModels(for: kind, force: force)
    pumpMain(until: { self.probeStore.status(for: kind) == .fetching })
    palette.sync()
  }

  /// 止めていた取得を `gate` で再開し、完了まで待って一覧へ反映する。
  func finishFetch(_ kind: HarnessAgentKind, releasing gate: AsyncGate) {
    gate.release()
    pumpMain(until: { self.probeStore.status(for: kind) != .fetching })
    palette.sync()
  }

  private var designOpenedAt: Date { DesignSceneFixtures.designOpenedAt }

  private func makeTarget() -> HarnessModelPaletteTarget {
    HarnessModelPaletteTarget(
      readState: { [weak self] in
        DesignSceneFixtures.harnessModelTargetState(
          parentHandoffBlocker: self?.parentHandoffBlocker)
      },
      initialCatalog: catalog(),
      refreshCatalog: { [weak self] in
        self?.catalog() ?? DesignSceneFixtures.harnessPreviewCatalog()
      },
      applySelection: .async { .switched(kind: $0.kind, model: nil) },
      openAdapterSettings: { _ in },
      usageStore: usageStore,
      modelProbeStore: probeStore,
      previewNow: designOpenedAt,
      isDraft: false,
      policy: HarnessFallbackPolicyReader(signals: policySignals))
  }

  private func catalog() -> HarnessModelCatalogSnapshot {
    let entries = HarnessAgentKind.allCases.map { kind in
      HarnessModelCatalogEntry(
        kind: kind, adapterStatus: DesignSceneFixtures.harnessAdapterStatus(kind, available: true),
        resolvedOptions: options[kind] ?? .empty, isCurrentRoot: kind == .claude)
    }
    return HarnessModelCatalogSnapshot(entries: entries)
  }

  private static func window(_ percent: Double, resetIn seconds: TimeInterval)
    -> HarnessQuotaWindow?
  {
    HarnessQuotaWindow(
      usedFraction: percent / 100,
      resetsAt: DesignSceneFixtures.designOpenedAt.addingTimeInterval(seconds),
      status: percent >= 100 ? .exceeded : nil)
  }

  private static func makeUsageStore() -> HarnessUsageStore {
    let provider = StubHarnessUsageProvider()
    provider.outcomes.set([
      .codex: .loaded(
        pools: [
          HarnessQuotaPool(
            id: HarnessQuotaPool.codexBasePoolId, label: nil,
            fiveHour: window(31, resetIn: 2 * hour), weekly: window(54, resetIn: 3 * day))
        ], overage: nil),
      .agy: .loaded(
        pools: [
          HarnessQuotaPool(
            id: "gemini", label: "Gemini Models",
            fiveHour: window(14, resetIn: 20 * minute), weekly: window(38, resetIn: 2 * day)),
          HarnessQuotaPool(
            id: "claude-gpt", label: "Claude & GPT",
            fiveHour: window(62, resetIn: 2.5 * hour), weekly: window(71, resetIn: 6 * day)),
        ], overage: nil),
    ])
    let store = HarnessUsageStore(provider: provider)
    store.now = { DesignSceneFixtures.designOpenedAt }
    let task = store.refresh(kinds: [.codex, .agy], force: true)
    HarnessEngineTestSupport.awaitMainVoid { await task.value }
    for (type, percent, resetIn) in [
      ("five_hour", 42.0, 3 * hour), ("seven_day", 61.0, 4 * day),
      ("seven_day_opus", 100.0, 3 * day + 5 * hour),
    ] {
      store.handleSignal(
        .claudeRateLimitReceived(
          HarnessACPClaudeRateLimit(
            rateLimitType: type, status: percent >= 100 ? .exceeded : nil,
            utilization: percent / 100,
            resetsAt: DesignSceneFixtures.designOpenedAt.addingTimeInterval(resetIn))))
    }
    return store
  }
}
