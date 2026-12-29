import AppKit
import OrbeEditorCore
import XCTest

@testable import Orbe

final class EditorTextContrastTests: OrbeTestCase {
  func testLightMutedAndWaitingTextMeetAAOnBgBase() throws {
    let ground = try composited([Theme.Color.bgBase], in: .aqua)
    let texts = [
      ("editor.muted", Theme.Color.editorMuted), ("editor.waiting", Theme.Color.editorWaiting),
    ]
    for (name, color) in texts {
      let ratio = OrbePalette.contrastRatio(try composited([color], in: .aqua), ground)
      XCTAssertGreaterThanOrEqual(
        ratio, 4.5, "light の \(name) が bg.base に対し AA 4.5 未満（\(String(format: "%.2f", ratio))）")
    }
  }

  @MainActor
  func testSyntaxTextOnChangedCharactersMeetsThreeToOne() throws {
    let (side, inline) = (DiffStyle.changesLayeredSideLeft, DiffStyle.changesLayeredInline)
    for name in [NSAppearance.Name.aqua, .darkAqua] {
      for (number, row) in side.lineStyles.enumerated() {
        guard case .color(let ground)? = row.background else { continue }
        let style = side.characterStyles[
          row.sign == "+" ? DiffStyle.addedCharacters : DiffStyle.removedCharacters]
        try assertReadable(style, on: [row.underlay, ground], in: name, "並列の行の見え方 \(number)")
      }
      for number in [
        DiffStyle.modified, DiffStyle.stagedModified, DiffStyle.stepStagedModified,
        DiffStyle.stepUnstagedModified,
      ] {
        for style in inline.characterStyles {
          try assertReadable(
            style, on: [inline.lineStyles[number].underlay], in: name,
            "インラインの行の見え方 \(number)")
        }
      }
    }
  }

  private func assertReadable(
    _ style: CharacterStyle, on grounds: [NSColor?], in name: NSAppearance.Name, _ place: String,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let colors = [Theme.Color.bgBase] + grounds.compactMap { $0 } + [style.background]
    let ground = try composited(colors, in: name)
    let inks =
      [("本文", Theme.Color.editorText)]
      + Theme.Color.syntaxRoleColors.map { ("\($0)", style.roleColors[$0] ?? $1) }
    for (role, color) in inks {
      let ratio = OrbePalette.contrastRatio(try composited([color], in: name), ground)
      XCTAssertGreaterThanOrEqual(
        ratio, 3,
        "\(name.rawValue) の\(place)で \(role) が 3 未満（\(String(format: "%.2f", ratio))）",
        file: file, line: line)
    }
  }

  private func composited(_ colors: [NSColor], in name: NSAppearance.Name) throws -> Int {
    var channels: [CGFloat] = []
    for color in colors {
      var resolved: NSColor?
      NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
        resolved = color.usingColorSpace(.sRGB)
      }
      let srgb = try XCTUnwrap(resolved)
      let (alpha, over) = (
        srgb.alphaComponent, [srgb.redComponent, srgb.greenComponent, srgb.blueComponent]
      )
      if channels.isEmpty {
        XCTAssertEqual(alpha, 1, "一番下の色は不透明")
        channels = over
      } else {
        channels = zip(channels, over).map { $0 * (1 - alpha) + $1 * alpha }
      }
    }
    return channels.reduce(0) { $0 << 8 | Int(($1 * 255).rounded()) }
  }
}
