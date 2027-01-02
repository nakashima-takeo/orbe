import OrbeTerminalCore
import OrbeTerminalWire

extension HostTerminalConnection {
  func write(_ input: [UInt8]) { send { _ in .input(input) } }

  func send(_ input: TerminalInputQueue.ControlInput) {
    switch input {
    case .text(let text):
      send { _ in .paste(Array(text.utf8)) }
      send { _ in .pasteEnd }
    case .key(let key): send { _ in .key(key) }
    }
  }

  func takeControl() { send { _ in .takeControl } }
  func gridReceived() { send { _ in .gridReceived } }
  func resize(_ size: TerminalSize) { send { _ in .resize(size) } }
  func setVisible(_ isVisible: Bool) { send { _ in .setVisible(isVisible) } }
  func clear() { send { _ in .clear } }
  func reset() { send { _ in .reset } }
  func stop() { send { _ in .stop } }
  func confirmReports() { send { _ in .reportsApplied } }
  func leave() { send { _ in .leave } }
}
