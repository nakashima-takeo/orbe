import Foundation
import OrbePaths
import os

final class LoginItem {
  enum Status: Equatable {
    case on
    case off
    case disabledInSystemSettings
  }

  static let registrationSettledKey = "OrbeLoginItemRegistrationSettled"

  private(set) var status: Status?
  private(set) var changeFailed = false
  var onUpdate: (() -> Void)?

  private let backend: any LoginItemBackend
  private let preferences: any PreferenceStoring
  private let channel: OrbePaths.Channel
  private let queue: DispatchQueue

  init(
    backend: any LoginItemBackend, preferences: any PreferenceStoring = AppPreferences.current,
    channel: OrbePaths.Channel = OrbePaths.channel,
    queue: DispatchQueue = DispatchQueue(label: "dev.orbe.login-item")
  ) {
    self.backend = backend
    self.preferences = preferences
    self.channel = channel
    self.queue = queue
  }

  func prepareAtLaunch(then onStatus: @escaping () -> Void) {
    queue.async { [self] in
      registerUnlessSettled()
      report(backend.status)
      DispatchQueue.main.async(execute: onStatus)
    }
  }

  func refresh() {
    queue.async { [self] in report(backend.status) }
  }

  func toggle() {
    guard let shown = status else { return }
    queue.async { [self] in
      let current = backend.status
      guard current == shown else { return report(current) }
      switch shown {
      case .on, .off:
        preferences.set(true, forKey: Self.registrationSettledKey)
        attempt(shown == .off ? backend.register : backend.unregister)
        let changed = backend.status
        report(changed, changeFailed: changed == shown)
      case .disabledInSystemSettings:
        report(current)
        DispatchQueue.main.async { self.backend.openSystemSettings() }
      }
    }
  }

  private func report(_ status: Status, changeFailed: Bool = false) {
    DispatchQueue.main.async { [self] in
      self.status = status
      self.changeFailed = changeFailed
      if status == .on { backend.excludeFromReopeningAtLogin() }
      onUpdate?()
    }
  }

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
      Log.loginItem.error(
        """
        change not accepted: \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
    }
  }
}
