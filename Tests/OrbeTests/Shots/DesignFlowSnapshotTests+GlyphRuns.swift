import AppKit
import CoreText
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testWorkspaceGlyphRuns() throws {
    let font = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("app/JuliaMono-Regular.ttf")
    guard CTFontManagerRegisterFontsForURL(font as CFURL, .process, nil) else {
      return XCTFail("点字グリフの割り当て先（JuliaMono）を登録できない: \(font.path)")
    }
    defer { CTFontManagerUnregisterFontsForURL(font as CFURL, .process, nil) }

    let size = NSSize(width: 500, height: 320)
    let workspace = WorkspacePaletteModel(localization: LocalizationStore(language: .ja))
    let items = [
      WorkspacePaletteModel.Item(
        id: UUID(), name: "⣷⣯⣷ spinner", isActive: true, dir: "/", canSetDir: true, canClose: true,
        live: .init(rollup: [], dormant: false))
    ]
    try flow(
      "workspace_glyph_runs", size: size,
      render: { paletteSnapshot(workspace.render, canvas: size) },
      steps: [
        ("workspace_row", { workspace.setItems(items) }),
        (
          "with_create_row",
          {
            workspace.render.query = "⣷⣯⣷ spin"
            workspace.render.onQueryChange()
          }
        ),
      ])
  }
}
