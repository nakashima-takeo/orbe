import AppKit
import OrbeEditorCore
import XCTest

@testable import Orbe

/// エディター面の文字が、地に対して読めるコントラスト比を保つこと（design-system.md §3）。壊れると、控えめな文字・待ち
/// （修正依頼・実行中など）を示す文字・diff の変わった字が、地に紛れて読めない。
final class EditorTextContrastTests: OrbeTestCase {
  /// 明るい配色の控えめな文字と待ちを示す文字は、`bg.base` の地に対して WCAG AA（4.5:1）を保つ。ファイルや変更の一覧の
  /// 列のように `bg.base` に色を重ねた地は測らない。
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

  /// diff の変わった字は、本文の色でもどの構文の色でも、行の地と字の地を `bg.base` に重ねた地に対して 3:1 を保つ——並列の行でも、
  /// インラインのまとまった行の消えた字と増えた字でも、ステージ済みの下地を敷く行でも、明暗どちらの配色でも。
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

  /// 見え方 `style` の字が、行の地 `grounds` と字の地を `bg.base` に重ねた地に対して 3:1 を保つ。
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

  /// 外観 `name` で解決した色を下から順に重ね、0xRRGGBB にする。一番下は不透明。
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
