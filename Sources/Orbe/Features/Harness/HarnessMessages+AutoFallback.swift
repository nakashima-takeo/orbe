import Foundation

/// 自動引き継ぎ・回復待ちで CLI へ送る指示と、履歴へ残す理由。
extension HarnessMessages {
  /// 自動引き継ぎ・回復後に同じ論理ターンを続けるときの続行指示の種類。
  enum AutoFallbackContinuation {
    /// 同じ CLI のままモデルだけを切り替えた。
    case modelSwitched
    /// 別 CLI へ引き継いだ（引き継ぎ情報はシステムプロンプトにある）。
    case handedOff
    /// 同じ CLI・モデルの利用枠が回復した。
    case recovered
  }

  /// 同じ論理ターンを続ける指示。別 CLI は元の会話を持たず、引き継ぎ情報の入力欄は短く切り詰めるので、元の依頼の
  /// 本文（スキルの手順を含む）を添える。
  static func autoFallbackContinuePrompt(
    _ continuation: AutoFallbackContinuation, originalDeliveries: [HarnessDelivery]
  ) -> String {
    switch continuation {
    case .modelSwitched:
      "利用枠の上限によりモデルを切り替えました。中断した作業を続けてください。"
    case .handedOff:
      "利用枠の上限により別の CLI へ引き継ぎました。引き継ぎ情報を確認し、中断した作業を続けてください。"
        + "中断した作業の元の依頼は次のとおりです。\n\n" + formatTurnPrompt(originalDeliveries)
    case .recovered:
      "利用枠が回復しました。中断した作業を続けてください。"
    }
  }

  static let fallbackExhaustedStopReason =
    "優先順のすべての候補が温存中または利用できないため、ターンを停止しました。"
  static let turnConnectionLostError = "接続が失われたため、ターンを続けられませんでした。"
  static let fallbackDisabledUnavailableReason =
    "指定された CLI・モデルが利用枠の上限に達しているか利用できないため、子セッションを開始できませんでした。"
  static let autoFallbackSwitchFailedReason = "自動引き継ぎの切り替えに失敗しました。"

  static func autoFallbackModelNotInOptions(_ model: String) -> String {
    "モデル \(model) は CLI のモデル一覧にありません。"
  }
}
