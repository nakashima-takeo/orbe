import Foundation
import OrbeRemoteWire

struct RemoteCaller {
  let deviceKey: Data
  // 受け取った要求を、この時刻より後に実行しない。
  let validUntil: ContinuousClock.Instant
}

enum ControlPeer {
  case controlSocket
  case device(RemoteCaller)

  func verb(named method: String) -> ControlVerb? {
    switch self {
    case .controlSocket: ControlServer.verbs[method]
    case .device(let caller):
      ControlServer.deviceOnlyVerbs[method]?.bound(to: caller)
        ?? ControlServer.verbsOpenToDevices[method]
    }
  }

  func sending(until validUntil: ContinuousClock.Instant) -> ControlPeer {
    switch self {
    case .controlSocket: self
    case .device(let caller):
      .device(RemoteCaller(deviceKey: caller.deviceKey, validUntil: validUntil))
    }
  }

  var isDevice: Bool { deviceKey != nil }

  var deviceKey: Data? {
    switch self {
    case .controlSocket: nil
    case .device(let caller): caller.deviceKey
    }
  }
}

extension ControlError {
  init(_ code: RemoteErrorCode) {
    let message =
      switch code {
      case .registrationExpired: "registration info expired"
      case .registrationUsed: "registration info used by another device"
      case .registrationDeclined: "registration declined"
      }
    self.init(code: code.rawValue, message: message)
  }
}
