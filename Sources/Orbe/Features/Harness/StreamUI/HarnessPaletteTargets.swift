import Foundation

/// モデルポップオーバーが読む切替対象の現在状態。
struct HarnessModelTargetState: Equatable, Sendable {
  /// 現在の CLI（ドラフトで全 CLI が利用不可なら `nil`）。
  let currentKind: HarnessAgentKind?
  let currentModel: String?
  /// 現在のモデルが明示指定か（ライブは常に `true`。ドラフトで CLI の既定モデルに従っているときは `false`）。
  let currentModelIsExplicit: Bool
  /// 同一 CLI 内の切替も止める拒否理由（Stage 1）。
  let modelSwitchBlocker: HarnessModelSwitchBlocker?
  /// 別 CLI への親ハンドオフだけを止める拒否理由（Stage 2 を含む上位集合）。
  let parentHandoffBlocker: HarnessParentHandoffBlocker?

  init(
    currentKind: HarnessAgentKind?,
    currentModel: String?,
    currentModelIsExplicit: Bool = true,
    modelSwitchBlocker: HarnessModelSwitchBlocker?,
    parentHandoffBlocker: HarnessParentHandoffBlocker?
  ) {
    self.currentKind = currentKind
    self.currentModel = currentModel
    self.currentModelIsExplicit = currentModelIsExplicit
    self.modelSwitchBlocker = modelSwitchBlocker
    self.parentHandoffBlocker = parentHandoffBlocker
  }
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

/// モデルの切替の適用口。ライブ会話は非同期（ACP への要求）、ドラフトは同期（構成の書き換えだけ）。
@MainActor
enum HarnessModelTargetApply {
  case sync((HarnessModelTargetSelection) -> HarnessModelTargetResult)
  case async((HarnessModelTargetSelection) async -> HarnessModelTargetResult)
}

/// 承認ポリシーの切替の適用口。ライブ会話は非同期、ドラフトは同期。
@MainActor
enum HarnessApprovalPolicyTargetApply {
  case sync((HarnessApprovalPolicy) -> HarnessSetApprovalPolicyResult)
  case async((HarnessApprovalPolicy) async -> HarnessSetApprovalPolicyResult)
}

/// モデルポップオーバーの接続口。ライブ会話と 0 ターン目ドラフトが同じ形で実装する。
@MainActor
struct HarnessModelPaletteTarget {
  /// 現在状態（`nil` は対象が消えた＝ポップオーバーを閉じる）。
  let readState: () -> HarnessModelTargetState?
  /// 開封時に 1 回だけ取得した、全 3 CLI のアダプタ診断付きカタログ。
  let initialCatalog: HarnessModelCatalogSnapshot
  /// 追従で呼ぶ、I/O を伴わないカタログの組み直し（候補・既定・現在の CLI）。
  let refreshCatalog: () -> HarnessModelCatalogSnapshot
  let applySelection: HarnessModelTargetApply
  let openAdapterSettings: (HarnessAgentKind) -> Void
  /// モデル候補を未接続の CLI から取得する（`force == true` は候補があっても取り直す）。
  let fetchModels: @MainActor (HarnessAgentKind, Bool) async -> Void
  let usageStore: HarnessUsageStore?
  let modelProbeStore: HarnessModelProbeStore?
  let previewNow: Date?
  let isDraft: Bool
}

struct HarnessApprovalPolicyTargetState: Equatable, Sendable {
  /// 対象の CLI（ドラフトで全 CLI が利用不可なら `nil`）。
  let kind: HarnessAgentKind?
  let currentPolicy: HarnessApprovalPolicy
  let blocker: HarnessApprovalPolicySwitchBlocker?
  let hasRunningNextTurnApprovalSession: Bool
}

/// 承認ポリシーポップオーバーの接続口。
@MainActor
struct HarnessApprovalPolicyPaletteTarget {
  let readState: () -> HarnessApprovalPolicyTargetState?
  let applyPolicy: HarnessApprovalPolicyTargetApply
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
  /// ハーネス画面の閲覧中セッション（ライブ・過去ログ閲覧の双方）か、0 ターン目のドラフト構成を基準にした接続口。
  static func fromStream(_ stream: HarnessStreamModel) -> HarnessUsageTarget {
    HarnessUsageTarget(
      readState: { [weak stream] in
        guard let stream else {
          return HarnessUsageTargetState(
            activeKind: nil, activeModel: nil, contextUsage: nil, location: nil)
        }
        if let draft = stream.draftPresentation {
          return HarnessUsageTargetState(
            activeKind: draft.kind, activeModel: draft.effectiveModel, contextUsage: nil,
            location: stream.workingLocation)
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
