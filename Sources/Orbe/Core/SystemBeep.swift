import AppKit

enum SystemBeep {
  nonisolated(unsafe) static var current: () -> Void = { NSSound.beep() }

  static func ring() {
    current()
  }
}
