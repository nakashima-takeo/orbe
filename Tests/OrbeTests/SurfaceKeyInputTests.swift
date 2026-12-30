import AppKit
import XCTest

@testable import Orbe

final class SurfaceKeyInputTests: OrbeTestCase {
  override func setUpWithError() throws {
    try super.setUpWithError()
    try stageCuratedDefaults()
  }

  private func repoRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  }

  func testCuratedDefaultsEncodeOptionAsAlt() throws {
    let defaults = try String(
      contentsOf: repoRoot().appendingPathComponent("app/orbe-defaults.conf"), encoding: .utf8)
    XCTAssertTrue(
      defaults.split(separator: "\n").contains("macos-option-as-alt = true"),
      "app/orbe-defaults.conf に macos-option-as-alt = true が無い（US / USInternational 以外で Option+<文字> が合成文字になる）"
    )
  }
}
