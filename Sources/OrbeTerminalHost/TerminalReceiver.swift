import Foundation
import OrbeTerminalCore
import OrbeTerminalWire

protocol TerminalReceiver: AnyObject, Sendable {
  func receive(_ update: HostedTerminal.Update)
}

extension HostedTerminal {
  enum Update: Sendable {
    case state(TerminalState)
    case screen(TerminalState, ScreenEncoding, [UInt8])
    case output([UInt8])
    case event(Event)
    case reports([Data])
    case replaced
  }
}
