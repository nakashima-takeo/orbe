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

  private var primaryChoice: Choice.ID? {
    switch self {
    case .questions: nil
    case .permission(let permission): permission.choices.first { $0.kind == .allowOnce }?.id
    case .plan(let plan): plan.choices.first?.id
    }
  }
}
