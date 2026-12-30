import Foundation
import OrbePaths

final class LoginItem {
  enum Status: Equatable {
    case on
    case off
    case disabledInSystemSettings
  }

  static let registrationSettledKey = "OrbeLoginItemRegistrationSettled"

  private let backend: any LoginItemBackend
  private let preferences: any PreferenceStoring
  private let channel: OrbePaths.Channel
  private let queue = DispatchQueue(label: "dev.orbe.login-item")

  init(
    backend: any LoginItemBackend, preferences: any PreferenceStoring = AppPreferences.current,
    channel: OrbePaths.Channel = OrbePaths.channel
  ) {
    self.backend = backend
    self.preferences = preferences
    self.channel = channel
  }

  var status: Status { queue.sync { backend.status } }

  func prepareAtLaunch() {
    queue.async { [self] in
      registerUnlessSettled()
      guard backend.status == .on else { return }
      DispatchQueue.main.async { self.backend.excludeFromReopeningAtLogin() }
    }
  }

  func turn(on isOn: Bool) -> Status {
    let status = queue.sync {
      preferences.set(true, forKey: Self.registrationSettledKey)
      attempt(isOn ? backend.register : backend.unregister)
      return backend.status
    }
    if status == .on { backend.excludeFromReopeningAtLogin() }
    return status
  }

  func openSystemSettings() { backend.openSystemSettings() }

  private func registerUnlessSettled() {
    guard channel == .release, preferences.bool(forKey: Self.registrationSettledKey) != true else {
      return
    }
    if backend.status == .off {
      attempt(backend.register)
      guard backend.status != .off else { return }
    }
    preferences.set(true, forKey: Self.registrationSettledKey)
  }

  private func attempt(_ change: () throws -> Void) {
    do {
      try change()
    } catch {
      NSLog("%@", "[login-item] change not accepted: \(error)")
    }
  }
}
