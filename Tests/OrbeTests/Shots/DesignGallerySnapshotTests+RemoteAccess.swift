import OrbeRemoteWire
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {
  func renderRemoteAccessSnapshots(dir: URL) throws {
    for language in [Language.ja, .en] {
      let mac = RemoteMac()
      defer { mac.stop() }
      let keys = PushKeyStore(directory: TestScratch.caseDir)
      defer { try? keys.delete() }
      let palette = SettingsPaletteModel(
        values: ScopedSettingsValues(global: SettingsLayer()), fontNames: [], agents: [],
        localization: LocalizationStore(language: language),
        remoteAccess: RemoteAccessSettings(
          access: mac.access, pushKeys: keys, chooseKeyFile: { nil }))
      palette.openSubpalette(.remoteAccess)
      palette.render.selected = 1
      palette.render.onActivate()
      try write(palette, language, height: 560, name: "registration", dir: dir)
      for name in ["iPhone", "iPad"] { try add(RemoteDevice(name: name), to: mac) }
      try write(palette, language, height: 360, name: "devices", dir: dir)
      palette.render.onActivate()
      try write(palette, language, height: 260, name: "device", dir: dir)
      try writePushStates(of: mac, keys, palette, language, dir: dir)
      XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o500), 0)
      mac.access.remove(mac.access.devices[1].deviceKey)
      XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o700), 0)
      try write(palette, language, height: 400, name: "list_not_saved", dir: dir)
      palette.settleSubpalette()
    }
  }

  private func writePushStates(
    of mac: RemoteMac, _ keys: PushKeyStore, _ palette: SettingsPaletteModel, _ language: Language,
    dir: URL
  ) throws {
    let devices = mac.access.devices.map(\.deviceKey)
    let sent = RemoteTimestamp(mac.access.date() - 180)
    for (index, key) in devices.enumerated() {
      let device = RemoteDevice()
      try mac.access.registerPush(device.pushDestination("a\(index)"), of: key)
    }
    mac.access.updatePush(of: devices[0]) { $0.failure = .init(reason: "Unregistered", at: sent) }
    mac.access.updatePush(of: devices[0]) { $0.destination = nil }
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

  private func add(_ device: RemoteDevice, to mac: RemoteMac) throws {
    var device = device
    device.info = try mac.offer()
    try mac.access.register(device.registration())
    mac.access.recordConnection(of: device.publicKey)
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
