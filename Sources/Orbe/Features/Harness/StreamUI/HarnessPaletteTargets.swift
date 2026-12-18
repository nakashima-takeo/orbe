import Foundation

/// モデルポップオーバーが読む切替対象の現在状態。
struct HarnessModelTargetState: Equatable, Sendable {
  let currentKind: HarnessAgentKind
  let currentModel: String?
  /// 同一 CLI 内の切替も止める拒否理由（Stage 1）。
  let modelSwitchBlocker: HarnessModelSwitchBlocker?
  /// 別 CLI への親ハンドオフだけを止める拒否理由（Stage 2 を含む上位集合）。
  let parentHandoffBlocker: HarnessParentHandoffBlocker?
}

/// モデルポップオーバーで確定した切替先。
struct HarnessModelTargetSelection: Equatable, Sendable {
  let kind: HarnessAgentKind
  let model: HarnessHandoffModelSelection
}

enum HarnessModelTargetResult: Equatable, Sendable {
  case switched(kind: HarnessAgentKind, model: String?)
  case rejected(String)
}

/// モデルポップオーバーの接続口。ライブ会話と 0 ターン目ドラフトが同じ形で実装する。
@MainActor
struct HarnessModelPaletteTarget {
  /// 現在状態（`nil` は対象が消えた＝ポップオーバーを閉じる）。
  let readState: () -> HarnessModelTargetState?
  /// 開封時 1 回だけ呼ぶ、全 3 CLI のアダプタ診断付きカタログ取得。
  let loadCatalog: () -> HarnessModelCatalogSnapshot
  /// ライブ追従で呼ぶ、I/O を伴わない候補だけの再解決。
  let refreshOptions: () -> [HarnessAgentKind: HarnessModelCatalogResolvedOptions]
  let applySelection: (HarnessModelTargetSelection) async -> HarnessModelTargetResult
  let openAdapterSettings: (HarnessAgentKind) -> Void
  let usageStore: HarnessUsageStore?
  let previewNow: Date?
  let isDraft: Bool
}

struct HarnessApprovalPolicyTargetState: Equatable, Sendable {
  let kind: HarnessAgentKind
  let currentPolicy: HarnessApprovalPolicy
  let blocker: HarnessApprovalPolicySwitchBlocker?
  let hasRunningNextTurnApprovalSession: Bool
}

/// 承認ポリシーポップオーバーの接続口。
@MainActor
struct HarnessApprovalPolicyPaletteTarget {
  let readState: () -> HarnessApprovalPolicyTargetState?
  let applyPolicy: (HarnessApprovalPolicy) async -> HarnessSetApprovalPolicyResult
}

struct HarnessUsageTargetState: Equatable, Sendable {
  /// 使用率を示す CLI（不明なら `nil`）。
  let activeKind: HarnessAgentKind?
  /// 代表プールの選択に使うモデル。
  let activeModel: String?
  /// ライブ会話で閲覧中セッションのコンテキスト使用量（未取得・過去閲覧・ドラフトは `nil`）。
  let contextUsage: HarnessContextUsage?
  /// フッター帯左の作業場所（接続口側が契機ごとに読み直した値。`readState` の中でファイルを読まない）。
  let location: HarnessWorkingLocation?
}

/// 常時 Usage フッター帯と詳細 Usage ポップオーバーの接続口。`readState` は末端ビューの `body` からだけ呼ぶ
/// （高頻度に変わるコンテキスト使用量の購読を末端に閉じる）。
@MainActor
struct HarnessUsageTarget {
  let readState: () -> HarnessUsageTargetState
  let usageStore: HarnessUsageStore?
  let previewNow: Date?
}

extension HarnessUsageTarget {
  /// ハーネス画面の閲覧中セッション（ライブ・過去ログ閲覧の双方）を基準にした接続口。
  static func fromStream(_ stream: HarnessStreamModel) -> HarnessUsageTarget {
    HarnessUsageTarget(
      readState: { [weak stream] in
        guard let stream else {
          return HarnessUsageTargetState(
            activeKind: nil, activeModel: nil, contextUsage: nil, location: nil)
        }
        let summary =
          stream.sessions.first { $0.id == stream.activeDisplayedSessionId }
          ?? stream.sessions.first { $0.id == stream.rootSessionId }
        return HarnessUsageTargetState(
          activeKind: summary?.kind,
          activeModel: summary?.model,
          contextUsage: stream.isLive ? stream.displayedContextUsage : nil,
          location: stream.workingLocation
        )
      },
      usageStore: stream.usageStore,
      previewNow: stream.previewNow
    )
  }
}

/// ハーネス画面が開封時と同じハブへライブ接続している間だけ、そのハブを返す（非ライブ化・差し替え・閉鎖で `nil`）。
@MainActor
private func boundLiveHub(_ stream: HarnessStreamModel?, _ hub: HarnessHub?) -> HarnessHub? {
  guard let hub, !hub.closing, stream?.liveHub === hub else { return nil }
  return hub
}

extension HarnessModelPaletteTarget {
  /// ハーネス画面の稼働中ハブへ接続する。同一 CLI はモデル切替、別 CLI は親ハンドオフへ委譲する。
  static func live(
    stream: HarnessStreamModel,
    hub: HarnessHub,
    runtime: HarnessRuntime,
    settings: @escaping () -> EffectiveSettings,
    openAdapterSettings: @escaping (HarnessAgentKind) -> Void
  ) -> HarnessModelPaletteTarget {
    HarnessModelPaletteTarget(
      readState: { [weak stream, weak hub] in
        guard let hub = boundLiveHub(stream, hub) else { return nil }
        let root = hub.sessionSnapshot(id: "s1")
        return HarnessModelTargetState(
          currentKind: root?.kind ?? hub.rootSession.kind,
          currentModel: root?.model ?? hub.modelChoice(forSession: "s1")?.currentValue,
          modelSwitchBlocker: hub.modelSwitchBlocker,
          parentHandoffBlocker: hub.parentHandoffBlocker
        )
      },
      loadCatalog: { [weak hub, weak runtime] in
        guard let runtime else {
          return HarnessModelCatalog.build(
            settings: settings(), adapterStatuses: [:], resolvedOptions: [:])
        }
        return runtime.modelCatalog(settings: settings(), currentHub: hub)
      },
      refreshOptions: { [weak hub, weak runtime] in
        guard let runtime else { return [:] }
        var resolved: [HarnessAgentKind: HarnessModelCatalogResolvedOptions] = [:]
        for kind in HarnessAgentKind.allCases {
          resolved[kind] = HarnessModelCatalog.resolveOptions(
            for: kind, hubRegistry: runtime.hubRegistry, currentHub: hub)
        }
        return resolved
      },
      applySelection: { [weak stream, weak hub] selection in
        guard let hub = boundLiveHub(stream, hub) else {
          return .rejected(HarnessParentHandoffBlocker.closing.message)
        }
        return await applyLiveSelection(selection, hub: hub)
      },
      openAdapterSettings: openAdapterSettings,
      usageStore: runtime.usageStore,
      previewNow: nil,
      isDraft: false
    )
  }

  private static func applyLiveSelection(
    _ selection: HarnessModelTargetSelection,
    hub: HarnessHub
  ) async -> HarnessModelTargetResult {
    let rootKind = hub.rootSession.kind
    guard selection.kind == rootKind else {
      switch await hub.handoffRoot(to: selection.kind, model: selection.model) {
      case .switched(let kind, let model): return .switched(kind: kind, model: model)
      case .rejected(let reason): return .rejected(reason)
      }
    }
    let requested: String?
    switch selection.model {
    case .explicit(let id): requested = id
    case .defaultModel(let id): requested = id
    }
    guard let requested else {
      return .switched(kind: rootKind, model: hub.sessionSnapshot(id: "s1")?.model)
    }
    switch await hub.setModel(requested) {
    case .switched(let model): return .switched(kind: rootKind, model: model)
    case .rejected(let reason): return .rejected(reason)
    }
  }
}

extension HarnessApprovalPolicyPaletteTarget {
  /// ハーネス画面の稼働中ハブの承認ポリシーへ接続する。
  static func live(stream: HarnessStreamModel, hub: HarnessHub)
    -> HarnessApprovalPolicyPaletteTarget
  {
    HarnessApprovalPolicyPaletteTarget(
      readState: { [weak stream, weak hub] in
        guard let hub = boundLiveHub(stream, hub) else { return nil }
        return HarnessApprovalPolicyTargetState(
          kind: hub.sessionSnapshot(id: "s1")?.kind ?? hub.rootSession.kind,
          currentPolicy: hub.approvalPolicy,
          blocker: hub.approvalPolicySwitchBlocker,
          hasRunningNextTurnApprovalSession: hub.hasRunningNextTurnApprovalSession
        )
      },
      applyPolicy: { [weak stream, weak hub] policy in
        guard let hub = boundLiveHub(stream, hub) else {
          return .rejected(HarnessParentHandoffBlocker.closing.message)
        }
        return await hub.setApprovalPolicy(policy)
      }
    )
  }
}
