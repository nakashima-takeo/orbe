import AppKit

enum LaunchOrigin {
  case user
  case loginItem
  case restoration

  init(_ event: UnsafePointer<AppleEvent>?) {
    let size = MemoryLayout<OSType>.size
    func value(_ read: (UnsafeMutableRawPointer) -> OSErr) -> OSType? {
      var value: OSType = 0
      return read(&value) == OSErr(noErr) ? value : nil
    }
    func parameter(_ keyword: Int) -> OSType? {
      value {
        AEGetParamPtr(event, AEKeyword(keyword), DescType(typeWildCard), nil, $0, size, nil)
      }
    }
    let id = value {
      AEGetAttributePtr(
        event, AEKeyword(keyEventIDAttr), DescType(typeWildCard), nil, $0, size, nil)
    }
    if id != OSType(kAEOpenApplication) {
      self = .user
    } else if parameter(Int(keyAEPropData)) == OSType(keyAELaunchedAsLogInItem) {
      self = .loginItem
    } else if parameter(Int(keyAERestoreAppState)) == OSType(kAEYes) {
      self = .restoration
    } else {
      self = .user
    }
  }

  func opensScreen(with loginItem: LoginItem?) -> Bool? {
    switch self {
    case .user: return true
    case .loginItem: return false
    case .restoration:
      guard let loginItem else { return true }
      return loginItem.status.map { $0 != .on }
    }
  }
}
