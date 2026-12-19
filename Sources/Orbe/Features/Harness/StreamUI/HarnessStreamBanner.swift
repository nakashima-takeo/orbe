import Foundation

struct HarnessStreamBanner: Equatable {
  enum Tone: Equatable {
    case neutral
    case warning
    case danger
  }

  /// 主・副テキストボタンのアクション。
  enum Action: Equatable {
    case configureAdapter(HarnessAgentKind?)
    case retryConnect
    case retryFreshSubmit
    case openModelPalette
    /// モデルポップオーバーを開く（全候補不可で、別のモデルを選び直すとき）。
    case selectModel
    case openUsagePopover
    case reconnect
    /// 会話全体を中断する（回復待ちの停止）。
    case interruptConversation
    /// 指定セッションを開く（親画面から回復待ちの子へ移る）。
    case inspectSession(sessionId: String, label: String)
  }

  /// 右端の閉じるボタンのアクション。
  enum DismissAction: Equatable {
    case dismissTransientError
    case returnToDraft
    /// 親の全候補枯渇の停止バナーを閉じる。
    case dismissExhaustedStopBanner
  }

  let tone: Tone
  let isConnecting: Bool
  /// 文言（残り時間を含むなら描画時刻から求め直す）。
  let message: HarnessDisplayText
  let primaryAction: Action?
  /// 主アクションの左に並べる副アクション（左から順）。
  let secondaryActions: [Action]
  let dismissAction: DismissAction?

  init(
    tone: Tone,
    isConnecting: Bool,
    message: HarnessDisplayText,
    primaryAction: Action?,
    secondaryActions: [Action],
    dismissAction: DismissAction? = nil
  ) {
    self.tone = tone
    self.isConnecting = isConnecting
    self.message = message
    self.primaryAction = primaryAction
    self.secondaryActions = secondaryActions
    self.dismissAction = dismissAction
  }
}
