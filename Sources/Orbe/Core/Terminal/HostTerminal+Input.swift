extension HostTerminal {
  var isAtPrompt: Bool { connection.isAtPrompt }

  var passesInput: Bool { inputs.handling == .pass }
}
