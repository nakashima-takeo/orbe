import Foundation
import OrbeTerminalWire

extension Refusal {
  var reason: String {
    switch self {
    case .launchFailed(let code): String(cString: strerror(code))
    case .idInUse: String(cString: strerror(EBUSY))
    case .terminalNotFound, .unknown: String(cString: strerror(EPROTO))
    }
  }
}
