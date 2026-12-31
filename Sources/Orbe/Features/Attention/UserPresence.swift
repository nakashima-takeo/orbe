import AppKit

struct UserPresence {
  struct Reading {
    var isLocked = false
    var isDisplayAsleep = false
    var isOnConsole = true
    var secondsSinceInput: TimeInterval = 0
    var secondsSinceOperation: TimeInterval = 0

    var canSeeScreen: Bool { !isLocked && !isDisplayAsleep && isOnConsole }
    var isPresent: Bool { canSeeScreen && secondsSinceInput < UserPresence.awayDelay }
    var lastOperation: Date { Date() - secondsSinceOperation }
  }

  static let awayDelay: TimeInterval = 120

  nonisolated(unsafe) static var makeOverride: (() -> UserPresence)?

  var read: () -> Reading
  var observe: (_ onChange: @escaping () -> Void) -> [NSObjectProtocol]
  var clock: TimerClock

  static func make() -> UserPresence { makeOverride?() ?? ThisMac().presence }
}

private final class ThisMac {
  private var isLocking = false

  var presence: UserPresence {
    UserPresence(read: read, observe: observe, clock: .continuous)
  }

  private func read() -> UserPresence.Reading {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    let isProtectedDataAvailable = MainActor.assumeIsolated {
      NSApplication.shared.isProtectedDataAvailable
    }
    let operations = (UserOperationMonitor.eventTypes + [.flagsChanged]).compactMap {
      CGEventType(rawValue: UInt32($0.rawValue))
    }
    return UserPresence.Reading(
      isLocked: isLocking || !isProtectedDataAvailable,
      isDisplayAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0,
      isOnConsole: session?[kCGSessionOnConsoleKey] as? Bool ?? true,
      secondsSinceInput: CGEventType(rawValue: ~0).map(secondsSince) ?? 0,
      secondsSinceOperation: operations.map(secondsSince).min() ?? 0)
  }

  private func secondsSince(_ event: CGEventType) -> TimeInterval {
    CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: event)
  }

  // AppKit はロックが始まった時点で知らせ、その後に保護されたデータが使えなくなっても知らせない。
  private func observe(_ onChange: @escaping () -> Void) -> [NSObjectProtocol] {
    let app = NotificationCenter.default
    let workspace = NSWorkspace.shared.notificationCenter
    let locks = [
      (NSNotification.Name.NSApplicationProtectedDataWillBecomeUnavailable, true),
      (NSNotification.Name.NSApplicationProtectedDataDidBecomeAvailable, false),
    ].map { name, isLocking in
      app.addObserver(forName: name, object: nil, queue: .main) { _ in
        self.isLocking = isLocking
        onChange()
      }
    }
    return locks
      + [
        NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
        NSWorkspace.sessionDidResignActiveNotification,
        NSWorkspace.sessionDidBecomeActiveNotification,
      ].map {
        workspace.addObserver(forName: $0, object: nil, queue: .main) { _ in onChange() }
      }
  }
}
