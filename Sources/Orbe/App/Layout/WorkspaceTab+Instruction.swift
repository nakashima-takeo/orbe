extension WorkspaceTab {
  var acceptsInstruction: Bool {
    switch body {
    case .terminal(let body): body.acceptsInstruction
    case .harness(let body): body.acceptsInstruction
    }
  }
}
