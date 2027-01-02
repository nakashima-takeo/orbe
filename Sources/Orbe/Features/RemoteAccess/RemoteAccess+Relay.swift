import Foundation
import OrbeRemoteWire

extension RemoteAccess: RelayStoring {
  var relay: RelayInstallation? { contents?.relay }

  // 保存できなければ、何も変えない。
  func saveRelay(_ relay: RelayInstallation) throws {
    try commit { $0.relay = relay }
    if route == .relay { closeEntrance() }
    if case .preparing(var preparation) = registration {
      preparation.waitingSince = nil
      registration = .preparing(preparation)
    }
    refresh()
  }

  // 中継の宛先を持つ登録は、中継が無くなると使えない。次に設置した中継で使えるようにもしない。
  func removeRelay() throws {
    let keepsDevices = contents?.route == .tailscale
    if !keepsDevices {
      closeOffer(nil)
      closeEntrance()
    }
    change { contents in
      contents.relay = nil
      if !keepsDevices { contents.devices = [] }
    }
    if !keepsDevices {
      disconnectAll()
      requestLog.forgetAll()
    }
    refresh()
    if let saveError { throw saveError }
  }

  func hasRepeatedFailures(_ device: RegisteredDevice) -> Bool {
    expectedPeers.hasRepeatedFailures(device.linkSecret.registrationId)
  }

  // 止まっている間は受け取りの確認を返せず、つながったままに見える。
  func willSleep() {
    guard route == .relay else { return }
    isAsleep = true
    disconnectAll()
    refresh()
  }

  func didWake() {
    guard isAsleep else { return }
    isAsleep = false
    refresh()
  }
}
