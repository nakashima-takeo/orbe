import CryptoKit
import OrbeRemoteWire
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {
  func renderRemoteAccessSnapshots(dir: URL) throws {
    for language in [Language.ja, .en] {
      var keyFailure: CryptoKitError? = .underlyingCoreCryptoError(error: -3)
      let mac = RemoteMac(makeMacKey: {
        if let keyFailure { throw keyFailure }
        return RemoteMac.makeMacKey()
      })
      defer { mac.stop() }
      let keys = PushKeyStore(directory: TestScratch.caseDir)
      defer { try? keys.delete() }
      let palette = openRemoteAccess(mac, keys, language, teamId: nil)
      palette.render.selected = 1
      palette.render.onActivate()
      try write(palette, language, height: 340, name: "registration_key_failed", dir: dir)
      keyFailure = nil
      palette.render.onActivate()
      try write(palette, language, height: 560, name: "registration", dir: dir)
      let info = try XCTUnwrap(mac.access.registrationInfo)
      let device = RemoteDevice()
      _ = try mac.propose(device, with: info)
      XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o500), 0)
      try mac.approve()
      XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o700), 0)
      try write(palette, language, height: 620, name: "registration_not_saved", dir: dir)
      let proposal = try mac.propose(device, with: info)
      try write(palette, language, height: 340, name: "registration_number", dir: dir)
      proposal.wire.teardown()
      pumpMain(until: { mac.pending?.visitor == nil }, "切断に気づかない")
      try write(palette, language, height: 340, name: "registration_reconnecting", dir: dir)
      palette.render.selected = 1
      palette.render.onActivate()
      try write(palette, language, height: 340, name: "registration_approved", dir: dir)
      palette.render.onActivate()
      _ = try mac.register(RemoteDevice(name: "iPad"))
      try write(palette, language, height: 360, name: "devices", dir: dir)
      palette.render.onActivate()
      try write(palette, language, height: 260, name: "device", dir: dir)
      palette.render.onEscape()
      try writePushStates(of: mac, keys, language, dir: dir)
      XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o500), 0)
      mac.access.remove(mac.access.devices[1].deviceKey)
      XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o700), 0)
      try write(palette, language, height: 400, name: "list_not_saved", dir: dir)
      palette.settleSubpalette()
    }
  }

  private func openRemoteAccess(
    _ mac: RemoteMac, _ keys: PushKeyStore, _ language: Language, teamId: String?
  ) -> SettingsPaletteModel {
    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(global: SettingsLayer()), fontNames: [], agents: [],
      localization: LocalizationStore(language: language),
      remoteAccess: RemoteAccessSettings(
        access: mac.access, installer: nil, pushKeys: keys, teamId: teamId,
        chooseKeyFile: { nil }))
    palette.openSubpalette(.remoteAccess)
    return palette
  }

  private func writePushStates(
    of mac: RemoteMac, _ keys: PushKeyStore, _ language: Language, dir: URL
  ) throws {
    let palette = openRemoteAccess(mac, keys, language, teamId: PushFixture.teamId)
    defer { palette.settleSubpalette() }
    let devices = mac.access.devices.map(\.deviceKey)
    let sent = RemoteTimestamp(mac.access.date() - 180)
    for (index, key) in devices.enumerated() {
      let device = RemoteDevice()
      try mac.access.registerPush(device.pushDestination("a\(index)"), of: key)
    }
    mac.access.updatePush(of: devices[0]) { $0.failure = .init(reason: "Unregistered", at: sent) }
    mac.access.updatePush(of: devices[0]) { $0.destination = nil }
    palette.render.selected = 4
    palette.render.onActivate()
    try write(palette, language, height: 260, name: "device_destination_invalid", dir: dir)
    palette.render.onLeft()
    palette.render.selected = 2
    palette.render.onActivate()
    try write(palette, language, height: 280, name: "key_none", dir: dir)
    try keys.importKey(from: PushKeyTests.keyFile())
    mac.access.updatePush(of: devices[1]) {
      $0.failure = .init(reason: "ExpiredProviderToken", isKeyRejected: true, at: sent)
    }
    try write(palette, language, height: 340, name: "key_rejected", dir: dir)
    palette.render.onLeft()
    try write(palette, language, height: 360, name: "list_push_failures", dir: dir)
    palette.render.selected = 5
    palette.render.onActivate()
    try write(palette, language, height: 260, name: "device_push_failed", dir: dir)
  }

  private func write(
    _ palette: SettingsPaletteModel, _ language: Language, height: CGFloat, name: String, dir: URL
  ) throws {
    let size = NSSize(width: 560, height: height)
    try writePNG(
      paletteSnapshot(palette.render, canvas: size)
        .environment(\.localization, palette.localization),
      size: size, name: "palette_settings_remote_access_\(name)_\(language.rawValue).png", dir: dir)
  }
}
