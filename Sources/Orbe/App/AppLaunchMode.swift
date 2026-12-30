import AppKit

enum AppLaunchMode: Equatable, Sendable {
  case interactive
  case screenClosed
  case backgroundOnly

  static var current: AppLaunchMode {
    resolve(
      infoDictionaryValue: Bundle.main.object(forInfoDictionaryKey: "LSBackgroundOnly"),
      arguments: CommandLine.arguments)
  }

  static func resolve(infoDictionaryValue value: Any?, arguments: [String]) -> AppLaunchMode {
    if isAffirmative(value) { return .backgroundOnly }
    return arguments.contains("--background") ? .screenClosed : .interactive
  }

  private static func isAffirmative(_ value: Any?) -> Bool {
    if let flag = value as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() {
      return flag.boolValue
    }
    guard let text = value as? String else { return false }
    return ["1", "true", "yes"].contains(
      text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
  }

  var openedAtLogin: AppLaunchMode { self == .interactive ? .screenClosed : self }

  var presentsUI: Bool { self != .backgroundOnly }
  var opensScreen: Bool { self == .interactive }

  var activationPolicy: NSApplication.ActivationPolicy {
    presentsUI ? .regular : .prohibited
  }

  func makeSoundPlayer() -> AgentSoundPlaying {
    presentsUI ? AgentSoundOutput.make() : SilentSoundPlayer()
  }
}
