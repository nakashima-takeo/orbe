enum ActionStyle: Equatable {
  case primary, secondary, destructive, plain
}

extension RequestContent {
  func style(of choice: Choice) -> ActionStyle {
    switch choice.kind {
    case .interrupt: .plain
    case .reject where !choice.requiresText: .destructive
    default: choice.id == primaryChoice ? .primary : .secondary
    }
  }

  func notice(for choice: Choice) -> String {
    switch (self, choice.kind) {
    case (_, .interrupt): "中断しました"
    case (_, .reject): "拒否しました"
    case (.permission, .allowOnce), (.permission, .allowAlways): "許可しました"
    case (.plan, .allowOnce), (.plan, .allowAlways): "承認しました"
    default: "回答を送信しました"
    }
  }

  private var primaryChoice: Choice.ID? {
    switch self {
    case .questions: nil
    case .permission(let permission): permission.choices.first { $0.kind == .allowOnce }?.id
    case .plan(_, let choices): choices.first?.id
    }
  }
}
