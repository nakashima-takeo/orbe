import XCTest

@testable import Orbe

final class OrbePaletteTests: OrbeTestCase {

  private func assertInkMeetsAA(_ palette: [Int], background: Int, mode: String, exempt: Set<Int>) {
    for slot in OrbePalette.inkSlots.subtracting(exempt).sorted() {
      let ratio = OrbePalette.contrastRatio(palette[slot], background)
      XCTAssertGreaterThanOrEqual(
        ratio, 4.5,
        "\(mode) ink スロット \(slot)（#\(String(format: "%06x", palette[slot]))）が背景に対し "
          + "AA 4.5 未満（\(String(format: "%.2f", ratio))）")
    }
  }

  func testDarkInkSlotsMeetAA() {
    assertInkMeetsAA(
      OrbePalette.termAnsiDark, background: OrbePalette.terminalDark.background,
      mode: "dark", exempt: OrbePalette.aaExemptDark)
  }

  func testLightInkSlotsMeetAA() {
    assertInkMeetsAA(
      OrbePalette.termAnsiLight, background: OrbePalette.terminalLight.background,
      mode: "light", exempt: OrbePalette.aaExemptLight)
  }

  func testSlotPartitionCoversAllSlots() {
    let ink = OrbePalette.inkSlots
    let structural = OrbePalette.structuralSlots
    XCTAssertTrue(ink.isDisjoint(with: structural), "ink と構造色は重複しない")
    XCTAssertEqual(ink.union(structural), Set(0...15), "0...15 を過不足なく覆う")
  }

  func testDarkConfMatchesCommitted() {
    assertConfMatchesCommitted(.dark, fileName: "OrbeDark")
  }

  func testLightConfMatchesCommitted() {
    assertConfMatchesCommitted(.light, fileName: "OrbeLight")
  }

  private func assertConfMatchesCommitted(_ mode: OrbePalette.Mode, fileName: String) {
    let url = repoRoot().appendingPathComponent("app/themes/\(fileName)")
    let rendered = OrbePalette.renderConf(mode)
    if ProcessInfo.processInfo.environment["ORBE_WRITE_THEMES"] == "1" {
      try? rendered.write(to: url, atomically: true, encoding: .utf8)
      return
    }
    let committed = (try? String(contentsOf: url, encoding: .utf8)) ?? "<no-file>"
    XCTAssertEqual(
      rendered, committed,
      "\(fileName) が SSOT と不一致。`ORBE_WRITE_THEMES=1 swift test` で再生成してコミットせよ")
  }

  func testConfThemeNamesResolveToCommittedFiles() {
    let generated = SettingsRegistry.descriptor(.theme).guiConf?(EffectiveSettings(SettingsLayer()))
    XCTAssertNotNil(generated, "theme は値非依存で常時 emit する")

    let defaults = try? String(
      contentsOf: repoRoot().appendingPathComponent("app/orbe-defaults.conf"), encoding: .utf8)
    let defaultsLine = defaults?.split(separator: "\n").first { $0.hasPrefix("theme = ") }
    XCTAssertNotNil(defaultsLine, "app/orbe-defaults.conf は theme 行を持つ")

    for line in [generated, defaultsLine.map(String.init)].compactMap({ $0 }) {
      let names = themeNames(in: line)
      XCTAssertEqual(names.count, 2, "`\(line)` から light/dark 2 つのテーマ名を取れる")
      for name in names {
        let url = repoRoot().appendingPathComponent("app/themes/\(name)")
        XCTAssertTrue(
          FileManager.default.fileExists(atPath: url.path),
          "`\(line)` が指す app/themes/\(name) が存在しない")
      }
    }
  }

  private func themeNames(in line: String) -> [String] {
    guard let rhs = line.split(separator: "=", maxSplits: 1).last else { return [] }
    return rhs.split(separator: ",").compactMap { part in
      let name = part.split(separator: ":").last?.trimmingCharacters(in: .whitespaces)
      return (name?.isEmpty ?? true) ? nil : name
    }
  }

  private func repoRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  }
}
