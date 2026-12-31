import Foundation

extension HarnessMessages {
  enum AutoFallbackContinuation {
    case modelSwitched
    case handedOff
    case recovered
  }

  static func turnPrompt(
    _ budget: ActiveTurnBudget,
    continuation: AutoFallbackContinuation?,
    cliCommands: [HarnessCLICommand],
    mcpNames: HarnessMCPConnectionNames
  ) -> String {
    func format(_ deliveries: [HarnessDelivery]) -> String {
      formatTurnPrompt(deliveries, cliCommands: cliCommands, mcpNames: mcpNames)
    }
    let steered = budget.steeredDeliveries
    guard let continuation, budget.hasProgress else {
      return format(budget.originalDeliveries + steered)
    }
    let instruction = autoFallbackContinueInstruction(continuation)
    switch continuation {
    case .handedOff:
      let subject = steered.isEmpty ? "中断した作業の元の依頼は" : "中断した作業の元の依頼と、作業の途中で届いた発言は"
      return instruction + "\(subject)次のとおりです。\n\n"
        + format(budget.originalDeliveries + steered)
    case .modelSwitched, .recovered:
      guard !steered.isEmpty else { return instruction }
      return instruction + "作業の途中で届いた発言は次のとおりです。\n\n" + format(steered)
    }
  }

  private static func autoFallbackContinueInstruction(
    _ continuation: AutoFallbackContinuation
  ) -> String {
    switch continuation {
    case .modelSwitched:
      "利用枠の上限によりモデルを切り替えました。中断した作業を続けてください。"
    case .handedOff:
      "利用枠の上限により別の CLI へ引き継ぎました。引き継ぎ情報を確認し、中断した作業を続けてください。"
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
  static let requiredModelMismatch = "指定したモデルが適用されていません。"
  static let requiredEffortMismatch = "指定した effort が適用されていません。"

  static func autoFallbackModelNotInOptions(_ model: String) -> String {
    "モデル \(model) は CLI のモデル一覧にありません。"
  }
}
