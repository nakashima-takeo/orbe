import OrbeRemoteWire
import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {
  func renderRemoteAccessSnapshots(dir: URL) throws {
    for language in [Language.ja, .en] {
      let mac = RemoteMac()
      defer { mac.stop() }
      let palette = SettingsPaletteModel(
        values: ScopedSettingsValues(global: SettingsLayer()), fontNames: [], agents: [],
        localization: LocalizationStore(language: language), remoteAccess: mac.access)
      palette.openSubpalette(.remoteAccess)
      palette.render.selected = 1
      palette.render.onActivate()
      try write(palette, language, height: 560, name: "registration", dir: dir)
      for name in ["iPhone", "iPad"] { try add(RemoteDevice(name: name), to: mac) }
      try write(palette, language, height: 360, name: "devices", dir: dir)
      palette.render.onActivate()
      try write(palette, language, height: 240, name: "device", dir: dir)
      palette.settleSubpalette()
    }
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
