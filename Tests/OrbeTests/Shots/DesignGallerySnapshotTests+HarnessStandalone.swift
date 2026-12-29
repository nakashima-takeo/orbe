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
      untrusted.context, role: nil,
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
      trusted.context, size: NSSize(width: 560, height: 900),
      name: "palette_settings_harness_standalone_overview.png", dir: dir)
    try renderPromptPreview(
      trusted.context, role: "auto:review",
      name: "palette_settings_harness_prompt_preview_role_with_instructions.png", dir: dir)
    try renderPromptPreview(
      trusted.context, role: "auto:plan",
      name: "palette_settings_harness_prompt_preview_role_without_instructions.png", dir: dir)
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
    _ context: HarnessSettingsContext, role: String?, name: String, dir: URL
  ) throws {
    let palette = makeHarnessPalette(context: context)
    palette.openSubpalette(.harnessPromptPreview)
    if let role {
      let ctrl = try XCTUnwrap(
        palette.activeSubpalette as? HarnessPromptPreviewSubpaletteController)
      let entry = try XCTUnwrap(
        ctrl.previewModel.availableRoles.first { $0.name.rawValue == role })
      ctrl.previewModel.selectTarget(.role(entry.identity))
    }
    let size = NSSize(width: 540, height: 640)
    try writePNG(
      paletteSnapshot(palette.render, canvas: size)
        .environment(\.localization, LocalizationStore(language: .ja)),
      size: size, name: name, dir: dir)
    palette.settleSubpalette()
  }
}
