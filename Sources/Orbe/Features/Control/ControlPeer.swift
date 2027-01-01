import Foundation
import OrbeRemoteWire

enum ControlPeer {
  case controlSocket
  case unauthenticated(SessionChallenge?)
  case device(key: Data)

  func verb(named method: String) -> ControlVerb? {
    switch self {
    case .controlSocket: ControlServer.verbs[method]
    case .unauthenticated: ControlServer.handshakeVerbs[method]
    case .device(let key):
      ControlServer.deviceOnlyVerbs[method]?.bound(to: key)
        ?? ControlServer.verbsOpenToDevices[method]
    }
  }

  var receiveLimit: Int? {
    switch self {
    case .controlSocket, .device: nil
    case .unauthenticated: 8 << 10
    }
  }

  var isDevice: Bool {
    if case .device = self { true } else { false }
  }

  func isDevice(_ deviceKey: Data) -> Bool {
    if case .device(deviceKey) = self { true } else { false }
  }

  func refusal(of method: String) -> ControlError {
    switch self {
    case .controlSocket, .device:
      ControlError(code: -32601, message: "method not found: \(method)")
    case .unauthenticated: ControlError(.notAuthenticated)
    }
  }
}

extension ControlError {
  init(_ code: RemoteErrorCode) {
    let message =
      switch code {
      case .notAuthenticated: "not authenticated"
      case .notRegistered: "device not registered"
      case .registrationExpired: "registration info expired"
      case .registrationUsed: "registration info already used"
      }
    self.init(code: code.rawValue, message: message)
  }
}
