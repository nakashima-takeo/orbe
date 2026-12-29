import AppKit
import ApplicationServices

struct CmdDoubleTapDetector {
  static let maxReleaseInterval: TimeInterval = 0.35

  enum Modifiers {
    case none
    case commandOnly
    case other
  }

  private enum Phase {
    case idle
    case firstDown
    case awaitingSecond(firstReleaseAt: TimeInterval)
    case secondDown(firstReleaseAt: TimeInterval)
    case poisoned
  }
  private var phase: Phase = .idle

  mutating func flagsChanged(_ modifiers: Modifiers, at t: TimeInterval) -> Bool {
    switch (phase, modifiers) {
    case (_, .other):
      phase = .poisoned
    case (.poisoned, .none):
      phase = .idle
    case (.poisoned, .commandOnly):
      break
    case (.idle, .commandOnly):
      phase = .firstDown
    case (.idle, .none):
      break
    case (.firstDown, .none):
      phase = .awaitingSecond(firstReleaseAt: t)
    case (.firstDown, .commandOnly):
      break
    case (.awaitingSecond(let t1), .commandOnly):
      phase = .secondDown(firstReleaseAt: t1)
    case (.awaitingSecond, .none):
      break
    case (.secondDown(let t1), .none):
      if t - t1 <= Self.maxReleaseInterval {
        phase = .idle
        return true
      }
      phase = .awaitingSecond(firstReleaseAt: t)
    case (.secondDown, .commandOnly):
      break
    }
    return false
  }

  mutating func interrupt() {
    switch phase {
    case .firstDown, .secondDown:
      phase = .poisoned
    case .awaitingSecond:
      phase = .idle
    case .idle, .poisoned:
      break
    }
  }

  static func classify(_ flags: NSEvent.ModifierFlags) -> Modifiers {
    let significant = flags.intersection([.command, .shift, .option, .control])
    if significant.isEmpty { return .none }
    return significant == .command ? .commandOnly : .other
  }
}

final class CmdDoubleTapMonitor {
  enum Scope { case local, global }

  private var detector = CmdDoubleTapDetector()
  private var monitors: [Any] = []
  private let onFire: () -> Void

  static var globalMonitoringPermitted: Bool {
    AXIsProcessTrusted() || CGPreflightListenEventAccess()
  }

  init(scope: Scope, onFire: @escaping () -> Void) {
    self.onFire = onFire
    let flagsMask: NSEvent.EventTypeMask = .flagsChanged
    let interruptMask: NSEvent.EventTypeMask = [
      .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown,
    ]
    switch scope {
    case .local:
      if let m = NSEvent.addLocalMonitorForEvents(
        matching: flagsMask,
        handler: { [weak self] in
          self?.observeFlags($0)
          return $0
        })
      {
        monitors.append(m)
      }
      if let m = NSEvent.addLocalMonitorForEvents(
        matching: interruptMask,
        handler: { [weak self] in
          self?.detector.interrupt()
          return $0
        })
      {
        monitors.append(m)
      }
    case .global:
      if let m = NSEvent.addGlobalMonitorForEvents(
        matching: flagsMask,
        handler: { [weak self] in
          self?.observeFlags($0)
        })
      {
        monitors.append(m)
      }
      if let m = NSEvent.addGlobalMonitorForEvents(
        matching: interruptMask,
        handler: { [weak self] _ in
          self?.detector.interrupt()
        })
      {
        monitors.append(m)
      }
    }
  }

  deinit {
    for m in monitors { NSEvent.removeMonitor(m) }
  }

  private func observeFlags(_ event: NSEvent) {
    if detector.flagsChanged(
      CmdDoubleTapDetector.classify(event.modifierFlags), at: event.timestamp)
    {
      onFire()
    }
  }
}
