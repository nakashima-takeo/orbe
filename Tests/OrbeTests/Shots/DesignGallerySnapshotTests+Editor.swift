import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {
  func renderEditorSnapshots(dir: URL) throws {
    let stage = NSSize(width: 640, height: 480)
    try writePNG(EditorEmptyFixtures.gallery(), size: stage, name: "editor_empty.png", dir: dir)
    try writePNG(
      EditorTextButtonFixtures.gallery(), size: NSSize(width: 760, height: 120),
      name: "editor_text_button.png", dir: dir)
    try writePNG(
      EditorFieldFrameFixtures.gallery(), size: NSSize(width: 960, height: 120),
      name: "editor_field_frame.png", dir: dir)
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let code = try EditorCodeFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { code.cleanup() }
    pumpMain(until: { code.isReady }, "index 版が届いて印が揃う")
    try writePNG(
      code.view, size: NSSize(width: 1200, height: 480), name: "editor_code.png", dir: dir)
  }
}
