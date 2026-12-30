import AppKit

enum LoginLaunchEvent {
  static var isCurrent: Bool { isLoginLaunch(NSAppleEventManager.shared().currentAppleEvent) }

  static func isLoginLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
    guard let event, event.eventID == AEEventID(kAEOpenApplication) else { return false }
    return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
      == OSType(keyAELaunchedAsLogInItem)
  }
}
