extension ControlServer {
  static func completionUpdate(_ screen: ControlScreen, _ p: ControlParams) {
    guard let tabId = try? p.optionalInt("tabId"), let buffer = try? p.optionalString("buffer"),
      let cursor = try? p.optionalInt("cursor")
    else { return }
    screen.controlCompletionUpdate(tabId: tabId, buffer: buffer, cursor: cursor)
  }

  static func completionEnd(_ screen: ControlScreen, _ p: ControlParams) {
    guard let tabId = try? p.optionalInt("tabId") else { return }
    screen.controlCompletionEnd(tabId: tabId)
  }

  static func completionAccept(_ screen: ControlScreen, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    let tabId = try p.optionalInt("tabId")
    let advance = try p.optionalBool("advance") ?? true
    return screen.controlCompletionAccept(tabId: tabId, advance: advance)
  }
}
