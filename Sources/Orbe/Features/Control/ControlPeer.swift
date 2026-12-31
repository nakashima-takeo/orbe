enum ControlPeer {
  case controlSocket

  var verbs: [String: ControlVerb] {
    switch self {
    case .controlSocket: ControlServer.verbs
    }
  }
}
