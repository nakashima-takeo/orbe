import AppKit

enum LaunchOrigin {
  case user
  case loginItem
  case restoration

  init(_ event: NSAppleEventDescriptor?) {
    func value(_ keyword: Int) -> OSType? {
      event?.paramDescriptor(forKeyword: AEKeyword(keyword))?.enumCodeValue
    }
    if event?.eventID != AEEventID(kAEOpenApplication) {
      self = .user
    } else if value(Int(keyAEPropData)) == OSType(keyAELaunchedAsLogInItem) {
      self = .loginItem
    } else if value(Int(keyAERestoreAppState)) == OSType(kAEYes) {
      self = .restoration
    } else {
      self = .user
    }
  }
}
