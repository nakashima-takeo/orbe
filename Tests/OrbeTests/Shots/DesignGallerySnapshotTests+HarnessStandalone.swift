import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 「ローカル単発」（概要・未信頼・空・役割の優先順）と合成プレビュー（役割切替・未信頼 `.orbe/`）の gallery。
/// 統一カタログの本物の配置（`HarnessExtensionShotFixture`）を読み込んで描く。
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
    try trusted.store.setRoleFallbackPriority(
      [HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4")], for: "writer", scope: .global)
    try renderStandalone(
      trusted.context, size: NSSize(width: 560, height: 900),
      name: "palette_settings_harness_standalone_overview.png", dir: dir)
    try renderStandalone(
      trusted.context, size: NSSize(width: 520, height: 420),
      name: "palette_settings_harness_standalone_role_priority.png", dir: dir
    ) { palette, ctrl in
      palette.render.selected = try XCTUnwrap(ctrl.rows.firstIndex(of: .role("reviewer")))
      palette.render.onActivate()
    }
    try renderPromptPreview(
      trusted.context, role: "auto:review",
      name: "palette_settings_harness_prompt_preview_role_with_instructions.png", dir: dir)
    try renderPromptPreview(
      trusted.context, role: "auto:plan",
      name: "palette_settings_harness_prompt_preview_role_without_instructions.png", dir: dir)
  }

  private func renderStandalone(
    _ context: HarnessSettingsContext, size: NSSize, name: String, dir: URL,
    navigate: ((SettingsPaletteModel, HarnessStandaloneSubpaletteController) throws -> Void)? = nil
  ) throws {
    let palette = makeHarnessPalette(context: context)
    palette.openSubpalette(.harnessStandalone)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessStandaloneSubpaletteController)
    try navigate?(palette, ctrl)
    try writePNG(
      paletteSnapshot(palette.render, canvas: size)
        .environment(\.localization, LocalizationStore(language: .ja)),
      size: size, name: name, dir: dir)
    palette.settleSubpalette()
  }

  /// `role` が `nil` のときは CLI の既定（`claude`）のまま撮る。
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
