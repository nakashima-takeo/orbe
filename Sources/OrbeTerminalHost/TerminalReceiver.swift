import Foundation
import OrbeTerminalCore
import OrbeTerminalWire

protocol TerminalReceiver: AnyObject, Sendable {
  func receive(_ update: HostedTerminal.Update)
}

extension HostedTerminal {
  enum Event: Equatable, Sendable {
    case title(String)
    case workingDirectory(String)
    case passwordInput(Bool)
    case atPrompt(Bool)
    case exited(ShellExit)
  }

  enum Update: Sendable {
    case state(TerminalState)
    case screen(TerminalState, ScreenEncoding, [UInt8])
    case grid(TerminalGrid, requiresFit: Bool)
    case output([UInt8])
    case event(Event)
    case reports([TerminalReport])
    case inputDiscarded
    case replaced
  }
}
