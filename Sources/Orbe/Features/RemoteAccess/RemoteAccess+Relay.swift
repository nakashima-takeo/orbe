import Foundation
import OrbeRemoteWire

extension RemoteAccess: RelayStoring {
  var relay: RelayInstallation? { contents?.relay }

  // 中継の応答が無いときは、あるかどうか分からないので nil。
  var isRelayMissing: Bool? {
    switch status {
    case .relay(.missing): true
    case .relay(.waiting), .relay(.refused): false
    default: nil
    }
  }

  func recordRelay(isMissing: Bool) {
    guard let relay, (relay.isMissing == true) != isMissing else { return }
    change { $0.relay?.isMissing = isMissing ? true : nil }
  }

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

  // 保存できなければ、何も変えない。
  func replaceRelay(with relay: RelayInstallation) throws {
    try commit { Self.discardRelay(in: &$0, replacedBy: relay) }
    finishDiscarding()
  }

  func removeRelay() {
    change { Self.discardRelay(in: &$0, replacedBy: nil) }
    finishDiscarding()
  }

  // 中継の宛先を持つ登録は、その中継が無くなると使えない。次に設置した中継で使えるようにもしない。
  private static func discardRelay(
    in contents: inout RemoteAccessFile.Contents, replacedBy relay: RelayInstallation?
  ) {
    contents.relay = relay
    if contents.route != .tailscale { contents.devices = [] }
  }

  private func finishDiscarding() {
    if contents?.route != .tailscale {
      closeOffer(nil)
      closeEntrance()
      disconnectAll()
      requestLog.forgetAll()
    }
    refresh()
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
