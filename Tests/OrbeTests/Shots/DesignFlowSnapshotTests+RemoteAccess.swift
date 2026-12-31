import OrbeRemoteWire
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testSettingsPaletteRemoteAccess() throws {
    let mac = RemoteMac()
    defer { mac.stop() }
    let settings = SettingsPaletteModel(
      values: ScopedSettingsValues(global: SettingsLayer()), fontNames: [], agents: ["claude"],
      localization: LocalizationStore(language: .ja),
      update: UpdateState(currentVersion: "0.9.0"), remoteAccess: mac.access)
    let stage = NSSize(width: 640, height: 640)
    let select: (Int) -> Void = { index in
      settings.render.selected = index
      settings.render.onActivate()
    }
    try flow(
      "settings_palette_remote_access", size: stage,
      render: {
        paletteOverlaySnapshot(settings.render, canvas: stage)
          .environment(\.localization, settings.localization)
      },
      appearances: [true, false],
      steps: [
        (
          "root",
          {
            settings.render.selected =
              settings.rootRowIndex(for: .subpalette(.remoteAccess)) ?? 0
          }
        ),
        ("off", { settings.render.onActivate() }),
        ("registration", { select(1) }),
        ("copied", { settings.render.onActivate() }),
        ("expired", { mac.clock.advance(by: RegistrationOffer.lifetime) }),
        ("renewed", { settings.render.onActivate() }),
        ("no_tailnet", { mac.monitor.change(to: nil) }),
        ("connected", { mac.monitor.change(to: RemoteMac.loopback) }),
        ("registered", { self.register(RemoteDevice(name: "執筆用の iPhone"), on: mac) }),
        ("device", { settings.render.onActivate() }),
        ("back", { settings.render.onEscape() }),
        ("disabled", { select(0) }),
      ])
  }

  private func register(_ device: RemoteDevice, on mac: RemoteMac) {
    var device = device
    device.info = mac.access.registrationInfo
    XCTAssertNoThrow(try mac.access.register(device.registration()))
    mac.access.recordConnection(of: device.publicKey)
  }
}
