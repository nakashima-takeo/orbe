import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

private struct PluginFormatsStage {
  let fixture: HarnessExtensionShotFixture
  let language: Language
  let dir: URL
}

extension DesignGallerySnapshotTests {
  func renderHarnessPluginFormatsGallery(dir: URL) throws {
    for language in [Language.ja, .en] {
      try renderUnsupportedComponentsOnly(language: language, dir: dir)
      try renderPluginFormats(language: language, dir: dir)
    }
  }

  private func renderUnsupportedComponentsOnly(language: Language, dir: URL) throws {
    let fixture = try HarnessExtensionShotFixture.make(
      name: "formats-gallery-unsupported", contents: .unsupportedComponentsOnly)
    defer { fixture.store.close() }
    try fixture.trustRepository()
    let stage = PluginFormatsStage(fixture: fixture, language: language, dir: dir)
    try renderRoot(stage, name: "root_unsupported_only")
    try renderSubpalette(stage, .harnessPlugins, height: 200, name: "list_unsupported_only")
  }

  private func renderPluginFormats(language: Language, dir: URL) throws {
    let fixture = try HarnessExtensionShotFixture.make(name: "formats-gallery")
    defer { fixture.store.close() }
    let stage = PluginFormatsStage(fixture: fixture, language: language, dir: dir)
    try renderSubpalette(stage, .harnessRepositoryTrust, height: 1_960, name: "repo_trust")
    try fixture.trustRepository()
    try renderRoot(stage, name: "root")
    try renderSubpalette(stage, .harnessPlugins, height: 410, name: "list")
    try renderPluginDetail(stage, "release-kit", height: 760)
    try renderPluginDetail(stage, "style-guide", height: 600)
    try renderPluginDetail(stage, "ops-tools", height: 890)
    try renderSubpalette(stage, .harnessStandalone, height: 1_640, name: "standalone")
  }

  private func renderRoot(_ stage: PluginFormatsStage, name: String) throws {
    let palette = makeHarnessPalette(context: stage.fixture.context, language: stage.language)
    palette.startHarnessExtensionScan()
    let plugins = try XCTUnwrap(palette.rootRowIndex(for: .subpalette(.harnessPlugins)))
    XCTAssertTrue(waitUntil { palette.render.rows[plugins].detail != nil })
    palette.render.selected = try XCTUnwrap(
      palette.rootRowIndex(for: .subpalette(.harnessStandalone)))
    try write(palette, stage, size: NSSize(width: 500, height: 480), name: name)
  }

  private func renderSubpalette(
    _ stage: PluginFormatsStage, _ id: SettingsSubpaletteID, height: CGFloat, name: String
  ) throws {
    let palette = makeHarnessPalette(context: stage.fixture.context, language: stage.language)
    palette.openSubpalette(id)
    try write(palette, stage, size: NSSize(width: 560, height: height), name: name)
  }

  private func renderPluginDetail(
    _ stage: PluginFormatsStage, _ plugin: String, height: CGFloat
  ) throws {
    let palette = makeHarnessPalette(context: stage.fixture.context, language: stage.language)
    palette.openSubpalette(.harnessPlugins)
    let controller = palette.activeSubpalette as? HarnessPluginsSubpaletteController
    palette.render.selected = try XCTUnwrap(controller?.listRows.firstIndex(of: .plugin(plugin)))
    palette.render.onActivate()
    try write(
      palette, stage, size: NSSize(width: 560, height: height), name: "detail_\(plugin)")
  }

  private func write(
    _ palette: SettingsPaletteModel, _ stage: PluginFormatsStage, size: NSSize, name: String
  ) throws {
    try writePNG(
      paletteSnapshot(palette.render, canvas: size)
        .environment(\.localization, LocalizationStore(language: stage.language)),
      size: size,
      name: "palette_settings_harness_formats_\(name)_\(stage.language.rawValue).png",
      dir: stage.dir)
    palette.settleSubpalette()
  }
}
