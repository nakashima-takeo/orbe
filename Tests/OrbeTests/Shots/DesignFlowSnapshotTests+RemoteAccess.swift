import OrbeRemoteWire
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testSettingsPaletteRemoteAccess() throws {
    let mac = RemoteMac()
    defer { mac.stop() }
    let settings = makeSettings(mac, teamId: nil)
    try flow(
      "settings_palette_remote_access", settings,
      steps: [
        (
          "root",
          {
            settings.render.selected =
              settings.rootRowIndex(for: .subpalette(.remoteAccess)) ?? 0
          }
        ),
        ("off", { settings.render.onActivate() }),
        ("registration", { self.select(1, in: settings) }),
        ("copied", { self.select(0, in: settings) }),
        ("expired", { mac.clock.advance(by: RegistrationOffer.lifetime) }),
        ("renewed", { settings.render.onActivate() }),
        ("no_tailnet", { mac.monitor.change(to: nil) }),
        ("connected", { mac.monitor.change(to: RemoteMac.loopback) }),
      ] + numberSteps(on: mac) + [
        ("approved", { self.select(1, in: settings) }),
        ("registered", { settings.render.onActivate() }),
        ("device", { settings.render.onActivate() }),
        ("back", { settings.render.onEscape() }),
        ("disabled", { self.select(0, in: settings) }),
        ("unregister_not_saved", { self.unregisterWithoutSaving(on: mac) }),
      ])
  }

  func testSettingsPaletteRemoteAccessPushKey() throws {
    let mac = RemoteMac()
    defer { mac.stop() }
    try mac.register()
    var chosen = TestScratch.caseDir.appendingPathComponent("key.p8")
    let settings = makeSettings(mac, teamId: PushFixture.teamId, chooseKeyFile: { chosen })
    let keyFile = try PushKeyTests.keyFile()
    try flow(
      "settings_palette_remote_access_push_key", settings,
      steps: [
        ("list", { settings.openSubpalette(.remoteAccess) }),
        ("key", { self.select(2, in: settings) }),
        ("unknown_id", { settings.render.onActivate() }),
        (
          "imported",
          {
            chosen = keyFile
            settings.render.onActivate()
          }
        ),
        ("in_list", { settings.render.onEscape() }),
        ("device", { self.select(4, in: settings) }),
      ])
  }

  private func makeSettings(
    _ mac: RemoteMac, teamId: String?, chooseKeyFile: @escaping @MainActor () -> URL? = { nil }
  ) -> SettingsPaletteModel {
    SettingsPaletteModel(
      values: ScopedSettingsValues(global: SettingsLayer()), fontNames: [], agents: ["claude"],
      localization: LocalizationStore(language: .ja),
      update: UpdateState(currentVersion: "0.9.0"),
      remoteAccess: RemoteAccessSettings(
        access: mac.access, installer: nil,
        pushKeys: PushKeyStore(directory: TestScratch.caseDir), teamId: teamId,
        chooseKeyFile: chooseKeyFile))
  }

  private func select(_ index: Int, in settings: SettingsPaletteModel) {
    settings.render.selected = index
    settings.render.onActivate()
  }

  private func flow(
    _ name: String, _ settings: SettingsPaletteModel,
    steps: [(label: String, action: () -> Void)]
  ) throws {
    let stage = NSSize(width: 640, height: 640)
    try flow(
      name, size: stage,
      render: {
        paletteOverlaySnapshot(settings.render, canvas: stage)
          .environment(\.localization, settings.localization)
      },
      appearances: [true, false], steps: steps)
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
