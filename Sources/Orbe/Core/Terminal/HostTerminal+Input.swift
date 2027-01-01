import Foundation

extension HostTerminal {
  var isAtPrompt: Bool { connection.isAtPrompt }

  var passesInput: Bool { inputs.handling == .pass }

  func reportInputReady() {
    if passesInput, !isCatchingUp { reportLater(.inputReady) }
  }

  // 知らせは、端末への呼び出しの外で届ける。
  func reportLater(_ event: TerminalEvent) {
    DispatchQueue.main.async { [weak self] in self?.onEvent?(event) }
  }
}
