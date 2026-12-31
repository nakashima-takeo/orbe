import AppKit

enum LaunchEvent {
  private static var onFirst: ((LaunchOrigin) -> Void)?

  // 起動のイベントは、applicationDidFinishLaunching より後に届くことがある。
  static func observeFirst(_ onFirst: @escaping (LaunchOrigin) -> Void) {
    self.onFirst = onFirst
    let result = AEInstallSpecialHandler(AEKeyword(keyPreDispatch), handler, false)
    if result != OSErr(noErr) { report(.user) }
  }

  private static let handler: AEEventHandlerUPP = { event, _, _ in
    AERemoveSpecialHandler(AEKeyword(keyPreDispatch), LaunchEvent.handler, false)
    LaunchEvent.report(LaunchOrigin(event))
    return OSErr(errAEEventNotHandled)
  }

  private static func report(_ origin: LaunchOrigin) {
    onFirst?(origin)
    onFirst = nil
  }
}
