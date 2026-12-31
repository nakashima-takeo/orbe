import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testSettingsPaletteHarnessRepositoryTrust() throws {
    let fixture = try HarnessExtensionShotFixture.make(name: "flow-harness-trust")
    defer { fixture.store.close() }
    let settings = makeHarnessFlowPalette(context: fixture.context)
    let entryIdx = try scannedRootIndex(.harnessRepositoryTrust, in: settings)
    let stage = NSSize(width: 560, height: 640)

    try flow(
      "settings_palette_harness_repository_trust", size: stage,
      render: { jaPaletteSnapshot(settings.render, canvas: stage) },
      appearances: [true, false],
      steps: [
        ("root_untrusted", { settings.render.selected = entryIdx }),
        ("preview_untrusted", { settings.render.onActivate() }),
        ("trusted", { settings.render.onActivate() }),
        ("revoked", { settings.render.onDelete() }),
        (
          "back_to_root",
          {
            settings.render.onLeft()
            XCTAssertTrue(
              waitUntil { settings.render.rows[entryIdx].detail?.hasPrefix("未信頼") == true })
          }
        ),
      ])
    settings.settleSubpalette()
  }

  func testSettingsPaletteHarnessPlugins() throws {
    let fixture = try HarnessExtensionShotFixture.make(name: "flow-harness-plugins")
    defer { fixture.store.close() }
    let settings = makeHarnessFlowPalette(context: fixture.context)
    let entryIdx = try scannedRootIndex(.harnessPlugins, in: settings)
    let stage = NSSize(width: 560, height: 640)
    let plugins = { settings.activeSubpalette as? HarnessPluginsSubpaletteController }
    let selectList = { (row: HarnessPluginRows.ListRowKind) in
      self.selectRow(plugins()?.listRows.firstIndex(of: row), in: settings)
    }
    let openFromList = { (name: String) in
      if plugins()?.page != .list { settings.render.onEscape() }
      selectList(.plugin(name))
      settings.render.onActivate()
    }
    let selectDetail = { (row: HarnessPluginRows.DetailRowKind) in
      self.selectRow(plugins()?.detailRows.firstIndex(of: row), in: settings)
    }

    try flow(
      "settings_palette_harness_plugins", size: stage,
      render: { jaPaletteSnapshot(settings.render, canvas: stage) },
      appearances: [true, false],
      steps: [
        ("root", { settings.render.selected = entryIdx }),
        ("list_untrusted", { settings.render.onActivate() }),
        ("list_filtered", { self.typeQuery("note", in: settings) }),
        (
          "inline_trust",
          {
            self.typeQuery("", in: settings)
            selectList(.untrustedGuide)
            settings.render.onActivate()
          }
        ),
        ("list_trusted", { self.trustAndReturn(in: settings) }),
        ("detail_claude_format", { openFromList("release-kit") }),
        ("detail_cursor_format", { openFromList("style-guide") }),
        ("detail_skipped_servers", { openFromList("ops-tools") }),
        ("detail_enabled", { openFromList("auto") }),
        (
          "detail_disabled",
          {
            selectDetail(.globalEnablement)
            settings.render.onActivate()
          }
        ),
      ])
    settings.settleSubpalette()
  }

  func testSettingsPaletteHarnessStandalone() throws {
    let fixture = try HarnessExtensionShotFixture.make(name: "flow-harness-standalone")
    defer { fixture.store.close() }
    let settings = makeHarnessFlowPalette(context: fixture.context)
    let entryIdx = try scannedRootIndex(.harnessStandalone, in: settings)
    let stage = NSSize(width: 560, height: 760)

    try flow(
      "settings_palette_harness_standalone", size: stage,
      render: { jaPaletteSnapshot(settings.render, canvas: stage) },
      appearances: [true, false],
      steps: [
        ("root", { settings.render.selected = entryIdx }),
        ("overview_untrusted", { settings.render.onActivate() }),
        ("inline_trust", { settings.render.onActivate() }),
        ("overview_trusted", { self.trustAndReturn(in: settings) }),
      ])
    settings.settleSubpalette()
  }

  private func scannedRootIndex(
    _ id: SettingsSubpaletteID, in settings: SettingsPaletteModel
  ) throws -> Int {
    settings.startHarnessExtensionScan()
    let index = try XCTUnwrap(settings.rootRowIndex(for: .subpalette(id)))
    XCTAssertTrue(waitUntil { settings.render.rows[index].detail != nil })
    return index
  }

  private func trustAndReturn(in settings: SettingsPaletteModel) {
    settings.render.onActivate()
    settings.render.onEscape()
  }

  private func selectRow(_ index: Int?, in settings: SettingsPaletteModel) {
    guard let index else { return XCTFail("撮影対象の行が見つからない") }
    settings.render.selected = index
  }

  private func typeQuery(_ query: String, in settings: SettingsPaletteModel) {
    settings.render.query = query
    settings.render.onQueryChange()
  }
}
