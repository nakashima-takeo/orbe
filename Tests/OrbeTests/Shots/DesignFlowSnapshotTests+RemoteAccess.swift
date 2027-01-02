import OrbeRemoteWire
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testSettingsPaletteRemoteAccess() throws {
    let mac = RemoteMac()
    defer { mac.stop() }
    let keys = PushKeyStore(directory: TestScratch.caseDir)
    var chosen = TestScratch.caseDir.appendingPathComponent("key.p8")
    let settings = SettingsPaletteModel(
      values: ScopedSettingsValues(global: SettingsLayer()), fontNames: [], agents: ["claude"],
      localization: LocalizationStore(language: .ja),
      update: UpdateState(currentVersion: "0.9.0"),
      remoteAccess: RemoteAccessSettings(
        access: mac.access, installer: nil, pushKeys: keys, chooseKeyFile: { chosen }))
    let keyFile = try PushKeyTests.keyFile()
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
      ] + numberSteps(on: mac) + [
        ("approved", { select(1) }),
        ("registered", { settings.render.onActivate() }),
        ("device", { settings.render.onActivate() }),
        ("back", { settings.render.onEscape() }),
        ("disabled", { select(0) }),
        ("key", { select(2) }),
        ("key_unknown_id", { settings.render.onActivate() }),
        (
          "key_imported",
          {
            chosen = keyFile
            settings.render.onActivate()
          }
        ),
        ("key_in_list", { settings.render.onEscape() }),
        ("unregister_not_saved", { self.unregisterWithoutSaving(on: mac) }),
      ])
  }

  private func numberSteps(on mac: RemoteMac) -> [(label: String, action: () -> Void)] {
    var proposal: RemoteMac.Proposal?
    return [
      (
        "number",
        {
          do {
            proposal = try mac.propose(
              RemoteDevice(name: "執筆用の iPhone"), with: XCTUnwrap(mac.access.registrationInfo))
          } catch {
            XCTFail("\(error)")
          }
        }
      ),
      (
        "reconnecting",
        {
          proposal?.wire.teardown()
          pumpMain(until: { mac.pending?.visitor == nil }, "切断に気づかない")
        }
      ),
    ]
  }

  private func unregisterWithoutSaving(on mac: RemoteMac) {
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o500), 0)
    for device in mac.access.devices { mac.access.remove(device.deviceKey) }
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o700), 0)
  }
}
