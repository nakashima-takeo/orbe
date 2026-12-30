import AppKit

enum AppLaunchMode: Equatable, Sendable {
  case interactive
  case backgroundOnly

  static var current: AppLaunchMode {
    resolve(infoDictionaryValue: Bundle.main.object(forInfoDictionaryKey: "LSBackgroundOnly"))
  }

  static func resolve(infoDictionaryValue value: Any?) -> AppLaunchMode {
    if let flag = value as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() {
      return flag.boolValue ? .backgroundOnly : .interactive
    }
    guard let text = value as? String else { return .interactive }
    switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "1", "true", "yes": return .backgroundOnly
    default: return .interactive
    }
  }

  var presentsUI: Bool { self == .interactive }

  var activationPolicy: NSApplication.ActivationPolicy {
    presentsUI ? .regular : .prohibited
  }

  func makeSoundPlayer() -> AgentSoundPlaying {
    presentsUI ? AgentSoundOutput.make() : SilentSoundPlayer()
  }
}
