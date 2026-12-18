import Foundation

/// 統合モデルポップオーバーの 1 行。
struct HarnessModelPopoverRow: Identifiable, Equatable {
  enum Action: Equatable {
    /// 現在選択中と同じ行（確定しても切り替えず閉じる）。
    case closeCurrent
    case select(HarnessModelTargetSelection)
    case openSettings(HarnessAgentKind)
    case fetchModels(HarnessAgentKind)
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
    /// モデル候補の取得など、切替以外の操作行。
    case action
    /// CLI 別のモデル候補取得の失敗表示。
    case error
  }

  enum TrailingTone: Equatable {
    case normal
    case danger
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
  var isFetching = false
  /// このモデルに効く利用枠のいずれかが上限到達（選択・確定はできる）。
  var isExhausted = false
  var trailingTone: TrailingTone = .normal

  /// 操作できない行として減光するか（取得中・失敗の表示行は状態を読ませるため減光しない）。
  var dimsAsDisabled: Bool { !isEnabled && !isFetching && style != .error }
}

/// CLI 見出し内の利用枠ごとの行のまとまり（`pool == nil` はサブ見出しなし）。
struct HarnessModelPopoverGroup: Identifiable, Equatable {
  let id: String
  let pool: HarnessQuotaPool?
  let rows: [HarnessModelPopoverRow]
}

/// 1 CLI 分の見出しと行。
struct HarnessModelPopoverSection: Identifiable, Equatable {
  let kind: HarnessAgentKind
  /// 別 CLI への切替だけを止める理由（見出し右端に出す）。
  let blockReason: String?
  /// 見出し右端に使用量を示す代表プール（利用枠ごとのサブ見出しへ分けたときは `nil`）。
  let headerPool: HarnessQuotaPool?
  /// 見出し右端にモデル候補の再取得ボタンを置くか。
  let showsRefreshButton: Bool
  let isFetching: Bool
  let groups: [HarnessModelPopoverGroup]

  var id: HarnessAgentKind { kind }
  var rows: [HarnessModelPopoverRow] { groups.flatMap(\.rows) }
}

struct HarnessModelPopoverContent: Equatable {
  let sections: [HarnessModelPopoverSection]
  /// 全 CLI で行が無いときの案内。
  let emptyMessage: String?

  var rows: [HarnessModelPopoverRow] { sections.flatMap(\.rows) }
}
