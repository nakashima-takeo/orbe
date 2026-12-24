import Foundation

@testable import Orbe

/// ハーネスのカード直結ポップオーバー（モデル・承認ポリシー・セッション・詳細 Usage）と常時 Usage フッター帯、
/// 親ハンドオフ境界線の撮影・契約テスト用 fixture。
@MainActor
extension DesignSceneFixtures {
  nonisolated static func harnessAdapterStatus(_ kind: HarnessAgentKind, available: Bool)
    -> HarnessAdapterStatus
  {
    HarnessAdapterStatus(
      kind: kind, customCommand: nil, managedState: .notInstalled,
      detectedPath: available ? "/usr/bin/\(kind.pathExecutable)" : nil,
      nodeToolchain: HarnessNodeToolchain(node: "/usr/bin/node", npm: "/usr/bin/npm"),
      resolution: available
        ? .launchable(
          .shellPATH(
            executable: "/usr/bin/\(kind.pathExecutable)", arguments: kind.pathArguments))
        : .failed(.adapterNotInstalled(kind)),
      updateState: nil)
  }

  nonisolated static func harnessCatalogOptions(_ values: [String])
    -> HarnessModelCatalogResolvedOptions
  {
    HarnessModelCatalogResolvedOptions(
      source: .live,
      options: values.map {
        HarnessModelCatalogOption(value: $0, displayName: $0, displayValue: $0)
      })
  }

  /// `claude`（現在の親・候補 3 件）、`codex`（キャッシュ 2 件）、`agy`（導入済み・未キャッシュ）のカタログ。
  nonisolated static func harnessPreviewCatalog(
    agyAvailable: Bool = true
  ) -> HarnessModelCatalogSnapshot {
    let entries = [
      HarnessModelCatalogEntry(
        kind: .claude, adapterStatus: harnessAdapterStatus(.claude, available: true),
        resolvedOptions: harnessCatalogOptions([
          "claude-opus-4-7", "claude-sonnet-4-6", "claude-haiku-4-5",
        ]),
        isCurrentRoot: true),
      HarnessModelCatalogEntry(
        kind: .codex, adapterStatus: harnessAdapterStatus(.codex, available: true),
        resolvedOptions: harnessCatalogOptions(["gpt-5.4", "gpt-5.4-mini"]),
        isCurrentRoot: false),
      HarnessModelCatalogEntry(
        kind: .agy, adapterStatus: harnessAdapterStatus(.agy, available: agyAvailable),
        resolvedOptions: .empty, isCurrentRoot: false),
    ]
    return HarnessModelCatalogSnapshot(entries: entries)
  }

  /// 見本用のモデルポップオーバー接続口（切替は `onApply` へ渡し、結果は既定で成功）。
  static func harnessPreviewModelTarget(
    state: HarnessModelTargetState = harnessModelTargetState(),
    catalog: HarnessModelCatalogSnapshot = harnessPreviewCatalog(),
    usageStore: HarnessUsageStore? = nil,
    modelProbeStore: HarnessModelProbeStore? = nil,
    policy: HarnessFallbackPolicyReader? = nil,
    onApply: @escaping (HarnessModelTargetSelection) -> HarnessModelTargetResult = {
      .switched(kind: $0.kind, model: nil)
    }
  ) -> HarnessModelPaletteTarget {
    HarnessModelPaletteTarget(
      readState: { state },
      initialCatalog: catalog,
      refreshCatalog: { catalog },
      applySelection: .async { onApply($0) },
      openAdapterSettings: { _ in },
      usageStore: usageStore,
      modelProbeStore: modelProbeStore,
      previewNow: designOpenedAt,
      isDraft: false,
      policy: policy ?? HarnessFallbackPolicyReader()
    )
  }

  nonisolated static func harnessModelTargetState(
    modelSwitchBlocker: HarnessModelSwitchBlocker? = nil,
    parentHandoffBlocker: HarnessParentHandoffBlocker? = nil
  ) -> HarnessModelTargetState {
    HarnessModelTargetState(
      currentKind: .claude, currentModel: "claude-opus-4-7",
      modelSwitchBlocker: modelSwitchBlocker, parentHandoffBlocker: parentHandoffBlocker)
  }

  static func harnessModelPopoverModel(
    state: HarnessModelTargetState = harnessModelTargetState(),
    usageStore: HarnessUsageStore? = nil,
    policy: HarnessFallbackPolicyReader? = nil,
    query: String = ""
  ) -> HarnessModelPaletteModel {
    let model = HarnessModelPaletteModel(
      workspaceId: UUID(), tabId: 1,
      target: harnessPreviewModelTarget(state: state, usageStore: usageStore, policy: policy),
      localization: LocalizationStore(language: .ja))!
    model.query = query
    return model
  }

  /// 見本の作業場所（`~/github/orbe` の `main`）。`long` は linked worktree と長いブランチ名。
  nonisolated static func harnessWorkingLocation(long: Bool = false) -> HarnessWorkingLocation {
    let path =
      long ? "/Users/demo/github/orbe-worktrees/harness-redesign-u6b" : "/Users/demo/github/orbe"
    return HarnessWorkingLocation.make(
      cwd: path, worktreeRoot: path,
      branch: long ? "epic/harness-redesign-u6b-unified-model-and-usage-ui" : "main",
      home: "/Users/demo")
  }

  /// 0 ターン目ドラフトのモデルポップオーバー（現在値は `stream` のドラフトの CLI と実効モデル）。
  static func harnessDraftModelPopoverModel(
    stream: HarnessStreamModel, usageStore: HarnessUsageStore? = nil,
    onApply: @escaping (HarnessModelTargetSelection) -> HarnessModelTargetResult = {
      .switched(kind: $0.kind, model: nil)
    }
  ) -> HarnessModelPaletteModel {
    let base = harnessPreviewCatalog()
    let catalog = HarnessModelCatalogSnapshot(
      entries: base.entries.map {
        HarnessModelCatalogEntry(
          kind: $0.kind, adapterStatus: $0.adapterStatus, resolvedOptions: $0.resolvedOptions,
          isCurrentRoot: false)
      })
    let target = HarnessModelPaletteTarget(
      readState: { [weak stream] in
        let presentation = stream?.draftPresentation
        return HarnessModelTargetState(
          currentKind: presentation?.kind, currentModel: presentation?.model,
          modelSwitchBlocker: nil, parentHandoffBlocker: nil)
      },
      initialCatalog: catalog,
      refreshCatalog: { catalog },
      applySelection: .sync(onApply),
      openAdapterSettings: { _ in },
      usageStore: usageStore,
      modelProbeStore: nil,
      previewNow: designOpenedAt,
      isDraft: true
    )
    return HarnessModelPaletteModel(
      workspaceId: UUID(), tabId: 1, target: target,
      localization: LocalizationStore(language: .ja))!
  }

  static func harnessApprovalPolicyPopoverModel(
    currentPolicy: HarnessApprovalPolicy = .auto,
    blocker: HarnessApprovalPolicySwitchBlocker? = nil,
    hasRunningNextTurnApprovalSession: Bool = false
  ) -> HarnessApprovalPolicyPaletteModel {
    let state = HarnessApprovalPolicyTargetState(
      kind: .claude, currentPolicy: currentPolicy, blocker: blocker,
      hasRunningNextTurnApprovalSession: hasRunningNextTurnApprovalSession)
    return HarnessApprovalPolicyPaletteModel(
      workspaceId: UUID(), tabId: 1,
      target: HarnessApprovalPolicyPaletteTarget(
        readState: { state }, applyPolicy: .sync { .switched($0) }),
      localization: LocalizationStore(language: .ja))!
  }

  static func harnessSessionsPopoverModel(
    activeSessionId: String = "s6",
    includeDuplicateAndUnsetModel: Bool = false
  ) -> HarnessSessionsPaletteModel {
    var sessions = harnessSampleSessions()
    if includeDuplicateAndUnsetModel {
      sessions.append(
        HarnessStreamSessionSummary(
          id: "s7", seq: 7, kind: .agy, parentId: "s1", role: "reviewer", roleSource: .user,
          model: nil, state: .idle))
    }
    return HarnessSessionsPaletteModel(
      workspaceId: UUID(), tabId: 1,
      snapshot: HarnessSessionsPaletteModel.Snapshot(
        sessions: sessions, inquiries: [], activeSessionId: activeSessionId))
  }

  // MARK: - Usage

  static func quotaWindow(_ percent: Double, resetIn seconds: TimeInterval)
    -> HarnessQuotaWindow?
  {
    HarnessQuotaWindow(
      usedFraction: percent / 100, resetsAt: designOpenedAt.addingTimeInterval(seconds),
      status: nil)
  }

  /// 3 CLI の使用率（`agy` は Gemini 枠と Claude 枠の 2 プール）。`tight` は閾値を越えた状態
  /// （`claude` の 5h が警告、`agy` の Gemini 7d が危険）。
  static func harnessPreviewQuotaPools(tight: Bool) -> [HarnessAgentKind: [HarnessQuotaPool]] {
    let minute: TimeInterval = 60
    let hour: TimeInterval = 3_600
    let day: TimeInterval = 86_400
    return [
      .claude: [
        HarnessQuotaPool(
          id: HarnessQuotaPool.claudeBasePoolId, label: nil,
          fiveHour: quotaWindow(
            tight ? 86 : 18, resetIn: tight ? 1.15 * hour : 3 * hour + 12 * minute + 30),
          weekly: quotaWindow(
            tight ? 62 : 36, resetIn: tight ? 3 * day + 4 * hour : 4 * day + 6 * hour + 30))
      ],
      .codex: [
        HarnessQuotaPool(
          id: "codex", label: nil, fiveHour: quotaWindow(0, resetIn: 5 * hour + 30),
          weekly: quotaWindow(9, resetIn: 5 * day + 2 * hour + 30))
      ],
      .agy: [
        HarnessQuotaPool(
          id: "gemini", label: "Gemini",
          fiveHour: quotaWindow(14, resetIn: 20 * minute + 30),
          weekly: quotaWindow(tight ? 96 : 88, resetIn: 2 * day + hour + 30)),
        HarnessQuotaPool(
          id: "claude", label: "Claude",
          fiveHour: quotaWindow(29, resetIn: 2.5 * hour),
          weekly: quotaWindow(45, resetIn: 6 * day)),
      ],
    ]
  }

  /// フォールバック見本の使用率（`claude` は 5h 上限、`codex` は余裕、`agy` の Gemini 枠は 7d 88%）。
  static func harnessFallbackPreviewQuotaPools() -> [HarnessAgentKind: [HarnessQuotaPool]] {
    let minute: TimeInterval = 60
    let hour: TimeInterval = 3_600
    let day: TimeInterval = 86_400
    return [
      .claude: [
        HarnessQuotaPool(
          id: HarnessQuotaPool.claudeBasePoolId, label: nil,
          fiveHour: quotaWindow(100, resetIn: 42 * minute + 30),
          weekly: quotaWindow(44, resetIn: 4 * day + 6 * hour + 30))
      ],
      .codex: [
        HarnessQuotaPool(
          id: "codex", label: nil, fiveHour: quotaWindow(12, resetIn: 4 * hour + 18 * minute + 30),
          weekly: quotaWindow(28, resetIn: 5 * day + 2 * hour + 30))
      ],
      .agy: [
        HarnessQuotaPool(
          id: "gemini", label: "Gemini Models",
          fiveHour: quotaWindow(14, resetIn: 20 * minute + 30),
          weekly: quotaWindow(88, resetIn: 2 * day + hour + 30)),
        HarnessQuotaPool(
          id: "claude", label: "Claude & GPT",
          fiveHour: quotaWindow(0, resetIn: 5 * hour),
          weekly: quotaWindow(1, resetIn: 4 * day + 12 * hour + 30)),
      ],
    ]
  }

  /// 使用率を取得済みの Usage ストア。`codex` / `agy` は未接続時取得（スタブ）、`claude` はライブ接続の
  /// レート上限通知で確定させる（本番と同じく `claude` は未接続時取得をしない）。
  static func harnessPreviewUsageStore(tight: Bool = false) -> HarnessUsageStore {
    harnessPreviewUsageStore(pools: harnessPreviewQuotaPools(tight: tight))
  }

  static func harnessPreviewUsageStore(pools: [HarnessAgentKind: [HarnessQuotaPool]])
    -> HarnessUsageStore
  {
    let provider = StubHarnessUsageProvider()
    provider.outcomes.set(
      pools.filter { $0.key != .claude }.mapValues { .loaded(pools: $0, overage: nil) })
    let store = HarnessUsageStore(provider: provider)
    store.now = { designOpenedAt }
    let task = store.refresh(kinds: [.codex, .agy], force: true)
    HarnessEngineTestSupport.awaitMainVoid { await task.value }
    if let plan = pools[.claude]?.first {
      for (type, window) in [("five_hour", plan.fiveHour), ("seven_day", plan.weekly)] {
        guard let window else { continue }
        store.handleSignal(
          .claudeRateLimitReceived(
            HarnessACPClaudeRateLimit(
              rateLimitType: type, status: window.status,
              utilization: window.usedFraction, resetsAt: window.resetsAt)))
      }
    }
    return store
  }

  static func harnessPreviewContextUsage(tight: Bool = false) -> HarnessContextUsage {
    HarnessContextUsage(
      usedTokens: tight ? 168_400 : 64_200, contextWindowSize: 200_000,
      cost: HarnessContextCost(amount: tight ? 2.14 : 0.42, currency: "USD"))
  }

  /// 常時 Usage フッター帯を持つライブ会話（親 `claude · opus-4-7`）。
  static func harnessUsageStreamModel(
    tight: Bool = false,
    longBranch: Bool = false,
    usageStore: HarnessUsageStore? = nil,
    inquiries: [HarnessInquiry] = [],
    hasRunningTurn: Bool = false,
    approvalPolicy: HarnessApprovalPolicy = .auto,
    fallbackPolicy: HarnessFallbackPolicyReader? = nil,
    stashItems: [HarnessStashItem] = []
  ) -> HarnessStreamModel {
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
        model: "claude-opus-4-7", state: hasRunningTurn ? .working : .idle),
      HarnessStreamSessionSummary(
        id: "s2", seq: 2, kind: .codex, parentId: "s1", role: "reviewer", roleSource: nil,
        model: "gpt-5.4", state: .working),
    ]
    let entries: [String: [HarnessEntry]] = [
      "s1": [
        .delivered(items: [
          HarnessDeliveredItem(
            kind: .human, summary: "Usage フッター帯を追加してください",
            shown: "Usage フッター帯を追加してください")
        ]),
        .message(text: "カード直下に常時 Usage フッター帯を置き、クリックで詳細を開くようにしました。"),
      ]
    ]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/github/orbe", sessions: sessions,
      entriesBySession: entries, inquiries: inquiries, previewNow: designOpenedAt,
      previewTurnStartedAt: harnessPreviewTurnStartedAt,
      contextUsageBySession: ["s1": harnessPreviewContextUsage(tight: tight)],
      usageStore: usageStore ?? harnessPreviewUsageStore(tight: tight),
      fallbackPolicy: fallbackPolicy,
      workingLocation: harnessWorkingLocation(long: longBranch), stashItems: stashItems)
    model.configurePreviewInteraction(
      isLive: true, hasRunningTurn: hasRunningTurn, approvalPolicy: approvalPolicy)
    return model
  }

  static func harnessUsagePopoverModel(stream: HarnessStreamModel) -> HarnessUsagePopoverModel {
    HarnessUsagePopoverModel(workspaceId: UUID(), tabId: 1, target: stream.usageTarget)
  }

  // MARK: - 親ハンドオフ

  /// `claude · opus-4-7` から `codex · gpt-5.4` へ親を切り替えた会話。
  static func harnessHandoffStreamModel(expanded: Bool = false) -> HarnessStreamModel {
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .codex, parentId: nil, role: nil, roleSource: nil,
        model: "gpt-5.4", state: .idle),
      HarnessStreamSessionSummary(
        id: "s2", seq: 2, kind: .claude, parentId: "s1", role: "reviewer", roleSource: nil,
        model: "claude-sonnet-4-6", state: .idle),
    ]
    let handoff = HarnessParentHandoffEntry(
      fromKind: .claude, fromModel: "claude-opus-4-7", toKind: .codex, toModel: "gpt-5.4",
      recentTurnCount: 6,
      changedFiles: [
        HarnessHandoffChangedFile(
          path: "Sources/Orbe/Features/Harness/StreamUI/HarnessUsageFooterStrip.swift",
          addedLines: 112, removedLines: 0),
        HarnessHandoffChangedFile(
          path: "Sources/Orbe/App/Layout/AppShell.swift", addedLines: 41, removedLines: 9),
      ],
      totalChangedFileCount: 5,
      resumableChildren: [
        HarnessHandoffResumableChild(
          id: "s2", role: "reviewer", kind: .claude, model: "claude-sonnet-4-6"),
        HarnessHandoffResumableChild(
          id: "s3", role: "explorer", kind: .agy, model: nil),
      ],
      totalResumableChildCount: 2)
    let entries: [String: [HarnessEntry]] = [
      "s1": [
        .delivered(items: [
          HarnessDeliveredItem(
            kind: .human, summary: "フッター帯を実装してください", shown: "フッター帯を実装してください")
        ]),
        .message(text: "フッター帯とポップオーバーを実装しました。"),
        .parentHandoff(handoff),
        .delivered(items: [
          HarnessDeliveredItem(
            kind: .human, summary: "続けてテストを書いてください", shown: "続けてテストを書いてください")
        ]),
        .message(text: "引き継いだ要約をもとに、契約テストを追加します。"),
      ]
    ]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/github/orbe", sessions: sessions,
      entriesBySession: entries, previewNow: designOpenedAt,
      previewTurnStartedAt: harnessPreviewTurnStartedAt)
    model.configurePreviewInteraction(isLive: true, hasRunningTurn: false, approvalPolicy: .auto)
    if expanded,
      let item = model.displayedItems.first(where: {
        if case .parentHandoff = $0.kind { return true }
        return false
      })
    {
      model.toggleLogExpanded(item.id)
    }
    return model
  }
}
