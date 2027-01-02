import OrbeTestSupport
import XCTest

@testable import Orbe

extension SettingsPaletteRelayTests {
  private static let deletesDevices =
    "中継サーバーが Cloudflare から削除されていた場合は、新しく設置し、デバイスの登録をすべて削除します。"

  func testAFailedReplacementKeepsTheRelayAndTheDevices() throws {
    let settings = try makeSettings(registeredBy: .relay)
    let (access, cloudflare) = (settings.mac.access, settings.cloudflare)
    settings.relay.refusal = .init(status: 404)
    settings.mac.network.change()
    pumpMain(until: { access.status == .relay(.missing) })
    (cloudflare.workers, cloudflare.subdomain) = ([], nil)
    let file = TestScratch.caseDir.appending(path: RemoteAccessFile.name)
    let (relay, devices) = (access.relay, access.devices.map(\.linkSecret))
    let saved = try Data(contentsOf: file)
    try settings.activate("中継サーバー")
    try settings.activate("もう一度設置")
    let steps: [CloudflareFake.Call?] = [.readSubdomain, .createSubdomain, .put, .expose, nil]
    for step in steps {
      if let step {
        cloudflare.faults[step] = [.refused(403, code: 10_000, message: "no")]
      } else {
        XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o500), 0)
      }
      try RelaySettings.answerAuthorization()
      settings.wait(for: "再試行")
      XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o700), 0)
      let name = step?.rawValue ?? "save"
      XCTAssertEqual(access.relay, relay, name)
      XCTAssertEqual(access.devices.map(\.linkSecret), devices, name)
      XCTAssertEqual(try Data(contentsOf: file), saved, name)
      XCTAssertEqual(cloudflare.workers, [], name)
      try settings.activate("再試行")
    }
    settings.relay.refusal = nil
    try RelaySettings.answerAuthorization()
    settings.wait(for: "登録の情報をコピー")
    XCTAssertNotEqual(access.relay, relay)
    XCTAssertEqual(access.devices.count, 0)
  }

  func testSettingUpAgainTellsThatTheDevicesMayBeDeleted() throws {
    let settings = try makeSettings(registeredBy: .relay)
    let access = settings.mac.access
    func tellsDeletion() -> Bool? {
      settings.row("もう一度設置")?.detail?.contains(Self.deletesDevices)
    }
    try settings.activate("中継サーバー")
    pumpMain(until: { access.status == .relay(.waiting) })
    XCTAssertEqual(tellsDeletion(), false)
    for (refusal, status, isTold) in [
      (StandInRelay.Refusal(status: 403, reason: "refused"), RelayConnector.Status.refused, false),
      (.init(status: 503), .unreachable, true),
    ] {
      settings.relay.refusal = refusal
      settings.mac.network.change()
      pumpMain(until: { access.status == .relay(status) }, "\(access.status)")
      XCTAssertEqual(tellsDeletion(), isTold, "\(status)")
    }
    access.setEnabled(false)
    XCTAssertEqual(tellsDeletion(), true)

    access.remove(access.devices[0].deviceKey)
    XCTAssertEqual(tellsDeletion(), false, "消える登録が無い")
  }

  func testDevicesThatUseTailscaleAreNotDeletedWithTheRelay() throws {
    let settings = try makeSettings(registeredBy: .tailscale)
    try settings.saveRelay()
    settings.mac.access.setEnabled(false)
    try settings.activate("中継サーバー")
    XCTAssertEqual(
      settings.row("もう一度設置")?.detail?.contains(Self.deletesDevices), false)
  }
}
