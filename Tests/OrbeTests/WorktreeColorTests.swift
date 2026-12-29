import XCTest

@testable import Orbe

final class WorktreeColorTests: OrbeTestCase {

  func testIndexIsFnv1aOfBasenameModuloPaletteSize() {
    XCTAssertEqual(WorktreePalette.count, 48, "表は 48 色")
    XCTAssertEqual(WorktreePalette.light.count, WorktreePalette.count)
    XCTAssertEqual(WorktreeColor.index(forKey: "/w/a"), 28, "FNV-1a(\"a\") = 0xe40c292c → mod 48")
    XCTAssertEqual(
      WorktreeColor.index(forKey: "/w/foobar"), 40, "FNV-1a(\"foobar\") = 0xbf9cf968 → mod 48")
  }

  func testIndexNormalizesToNFC() {
    let nfc = "/w/caf\u{E9}"
    let nfd = "/w/cafe\u{301}"
    XCTAssertEqual(WorktreeColor.index(forKey: nfd), WorktreeColor.index(forKey: nfc))
    XCTAssertEqual(WorktreeColor.index(forKey: nfc), 25, "NFC の UTF-8 で符号化")
  }

  func testPaletteColorsAreDistinct() {
    XCTAssertEqual(Set(WorktreePalette.dark).count, WorktreePalette.count)
    XCTAssertEqual(Set(WorktreePalette.light).count, WorktreePalette.count)
  }

  func testCommittedPaletteMatchesGeneratorOutput() throws {
    let root = repoRoot()
    let script = root.appendingPathComponent("scripts/gen-worktree-palette.py")
    let committed = try String(
      contentsOf: root.appendingPathComponent("Sources/Orbe/DesignSystem/WorktreePalette.swift"),
      encoding: .utf8)

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [
      "python3", "-B", "-c",
      """
      import importlib.util, sys
      spec = importlib.util.spec_from_file_location("gen", sys.argv[1])
      mod = importlib.util.module_from_spec(spec)
      spec.loader.exec_module(mod)
      sys.stdout.write(mod.generate())
      """,
      script.path,
    ]
    let out = Pipe()
    process.standardOutput = out
    try process.run()
    let rendered = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
    process.waitUntilExit()

    XCTAssertEqual(process.terminationStatus, 0, "生成スクリプトが走る")
    XCTAssertEqual(
      rendered, committed,
      "WorktreePalette.swift が生成物と不一致。`python3 scripts/gen-worktree-palette.py` で再生成してコミットせよ")
  }

  private func repoRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  }
}
