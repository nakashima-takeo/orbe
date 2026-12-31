import OrbeRemoteWire

extension ControlServer {
  static func readConversation(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    target.controlReadConversation(tabId: try p.int("tabId")).flatMap(object)
  }
}
