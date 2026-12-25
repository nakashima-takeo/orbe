import AppKit
import OrbeTestSupport

@testable import Orbe

final class OptionHoldDriver {
  private let monitor: OptionHoldMonitor
  private let window: NSWindow
  var actualModifiers: NSEvent.ModifierFlags = []

  init(_ monitor: OptionHoldMonitor, in window: NSWindow) {
    self.monitor = monitor
    self.window = window
    monitor.probe = OptionHoldMonitor.Probe(
      modifiers: { [unowned self] in actualModifiers }, mouseButtonDown: { false },
      pointer: { .zero })
  }

  convenience init(_ wc: WindowController) {
    self.init(wc.optionHold, in: wc.window)
  }

  func send(_ flags: NSEvent.ModifierFlags) {
    actualModifiers = flags
    let event = NSEvent.keyEvent(
      with: .flagsChanged, location: .zero, modifierFlags: flags,
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58)!
    NSApp.sendEvent(event)
  }

  func hold(file: StaticString = #filePath, line: UInt = #line) {
    send(.option)
    pumpMain(until: { monitor.isHolding }, timeout: 1, "⌥ の長押しが成立する", file: file, line: line)
  }
}
