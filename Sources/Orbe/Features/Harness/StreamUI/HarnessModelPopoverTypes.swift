import Foundation

/// 統合モデルポップオーバーの 1 行。
struct HarnessModelPopoverRow: Identifiable, Equatable {
  enum Action: Equatable {
    /// 現在選択中と同じ行（確定しても切り替えず閉じる）。
    case closeCurrent
    case select(HarnessModelTargetSelection)
    case openSettings(HarnessAgentKind)
  }

  enum Style: Equatable {
    /// モデル ID を等幅で示す候補行。
    case model
    /// 既定モデルで開始・任意 ID 指定などの案内文行。
    case phrase
    /// アダプタ未導入・設定エラーの警告行。
    case setup
    /// 選べない案内行。
    case info
  }

  let id: String
  let kind: HarnessAgentKind
  let style: Style
  let label: String
  let trailing: String?
  let isCurrent: Bool
  let showsDefaultBadge: Bool
  let action: Action?
  let isEnabled: Bool
  /// 開封時・絞り込み時の初期選択に置いてよい行か。
  let isAutoSelectable: Bool
}

/// 1 CLI 分の見出しと行。
struct HarnessModelPopoverSection: Identifiable, Equatable {
  let kind: HarnessAgentKind
  /// 別 CLI への切替だけを止める理由（見出し右端に出す）。
  let blockReason: String?
  /// 見出し右端の使用量を代表プールで示すか。
  let showsQuota: Bool
  /// 代表プールの選択に使うモデル。
  let quotaModel: String?
  let rows: [HarnessModelPopoverRow]

  var id: HarnessAgentKind { kind }
}

struct HarnessModelPopoverContent: Equatable {
  let sections: [HarnessModelPopoverSection]
  /// 全 CLI で行が無いときの案内。
  let emptyMessage: String?

  var rows: [HarnessModelPopoverRow] { sections.flatMap(\.rows) }
}
