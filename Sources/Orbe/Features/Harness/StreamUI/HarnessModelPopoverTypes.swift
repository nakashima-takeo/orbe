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
    /// 既定モデル・任意 ID 指定などの案内文行。
    case phrase
    /// アダプタ未導入・設定エラーの警告行。
    case setup
    /// 選べない案内行。
    case info
    /// CLI 別のモデル候補取得の失敗表示。
    case error
  }

  enum TrailingTone: Equatable {
    case normal
    /// しきい値へ到達した枠の要約（`7d 98%`）。
    case danger
    /// 温存中の表示（`温存中`）。
    case muted
  }

  let id: String
  let kind: HarnessAgentKind
  let style: Style
  let label: String
  let trailing: String?
  let isCurrent: Bool
  let action: Action?
  let isEnabled: Bool
  /// 開封時・絞り込み時の初期選択に置いてよい行か。
  let isAutoSelectable: Bool
  /// 利用枠のしきい値到達・温存で自動選択の対象外（減光する。選択・確定はできる）。
  var isUnavailable = false
  var trailingTone: TrailingTone = .normal

  /// 操作できない行として減光するか（失敗の表示行は状態を読ませるため減光しない）。
  var dimsAsDisabled: Bool { !isEnabled && style != .error }
}

/// CLI 見出し内の利用枠ごとの行のまとまり（`pool == nil` はサブ見出しなし）。
struct HarnessModelPopoverGroup: Identifiable, Equatable {
  let id: String
  let pool: HarnessQuotaPool?
  /// サブ見出しのプールが温存中（右端に使用量の代わりに `温存中` を出す）。
  var isPoolReserved = false
  let rows: [HarnessModelPopoverRow]
}

/// 1 CLI 分の見出しと行。
struct HarnessModelPopoverSection: Identifiable, Equatable {
  enum HeaderFetchAction: Equatable {
    /// 未取得 CLI の初回候補取得（`force: false`）。
    case fetch
    /// キャッシュ済み CLI の再取得（`force: true`）。
    case refetch
  }

  let kind: HarnessAgentKind
  /// 別 CLI への切替だけを止める理由（見出し右端に出す）。
  let blockReason: String?
  /// 見出し右端に使用量を示す代表プール（利用枠ごとのサブ見出しへ分けたときは `nil`）。
  let headerPool: HarnessQuotaPool?
  /// 見出しのプールが温存中（右端に使用量の代わりに `温存中` を出す）。
  var isHeaderPoolReserved = false
  /// 見出し右端に置くモデル候補の取得／再取得アクション。
  let headerFetchAction: HeaderFetchAction?
  let isFetching: Bool
  let groups: [HarnessModelPopoverGroup]

  var id: HarnessAgentKind { kind }
  var rows: [HarnessModelPopoverRow] { groups.flatMap(\.rows) }
}

struct HarnessModelPopoverContent: Equatable {
  let sections: [HarnessModelPopoverSection]
  /// 全 CLI で行が無いときの案内。
  let emptyMessage: String?
  /// 使用量の色付けとリセットまでの残り時間の表示に使う実効のしきい値。
  var threshold = HarnessFallbackThreshold.defaultValue

  var rows: [HarnessModelPopoverRow] { sections.flatMap(\.rows) }
}
