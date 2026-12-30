import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {
  func renderHarnessStandaloneGallery(dir: URL) throws {
    let untrusted = try HarnessExtensionShotFixture.make(name: "standalone-gallery-untrusted")
    defer { untrusted.store.close() }
    try renderStandalone(
      untrusted.context, size: NSSize(width: 560, height: 760),
      name: "palette_settings_harness_standalone_untrusted.png", dir: dir)
    try renderPromptPreview(
      untrusted.context, agent: nil,
      name: "palette_settings_harness_prompt_preview_untrusted_repo.png", dir: dir)

    let empty = try HarnessExtensionShotFixture.make(
      name: "standalone-gallery-empty", standalone: false)
    defer { empty.store.close() }
    try renderStandalone(
      empty.context, size: NSSize(width: 560, height: 460),
      name: "palette_settings_harness_standalone_empty.png", dir: dir)

    let trusted = try HarnessExtensionShotFixture.make(name: "standalone-gallery-trusted")
    defer { trusted.store.close() }
    try trusted.trustRepository()
    try renderStandalone(
      trusted.context, size: NSSize(width: 560, height: 1_460),
      name: "palette_settings_harness_standalone_overview.png", dir: dir)
    try renderPromptPreview(
      trusted.context, agent: "auto:review", height: 2_500,
      name: "palette_settings_harness_prompt_preview_agent_with_instructions.png", dir: dir)
    try renderPromptPreview(
      trusted.context, agent: "auto:plan",
      name: "palette_settings_harness_prompt_preview_agent_without_instructions.png", dir: dir)
  }

  private func renderStandalone(
    _ context: HarnessSettingsContext, size: NSSize, name: String, dir: URL
  ) throws {
    let palette = makeHarnessPalette(context: context)
    palette.openSubpalette(.harnessStandalone)
    try writePNG(
      paletteSnapshot(palette.render, canvas: size)
        .environment(\.localization, LocalizationStore(language: .ja)),
      size: size, name: name, dir: dir)
    palette.settleSubpalette()
  }

  private func renderPromptPreview(
    _ context: HarnessSettingsContext, agent: String?, height: CGFloat = 640, name: String,
    dir: URL
  ) throws {
    let palette = makeHarnessPalette(context: context)
    palette.openSubpalette(.harnessPromptPreview)
    if let agent {
      let ctrl = try XCTUnwrap(
        palette.activeSubpalette as? HarnessPromptPreviewSubpaletteController)
      let entry = try XCTUnwrap(
        ctrl.previewModel.availableAgents.first { $0.name.rawValue == agent })
      ctrl.previewModel.selectTarget(.agent(entry.identity))
    }
    let size = NSSize(width: 540, height: height)
    try writePNG(
      paletteSnapshot(palette.render, canvas: size)
        .environment(\.localization, LocalizationStore(language: .ja)),
      size: size, name: name, dir: dir)
    palette.settleSubpalette()
  }
}
