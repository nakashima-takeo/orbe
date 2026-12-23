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

  /// 並列の diff の変わった字は、本文の色でもどの構文の色でも、行の地と字の地を `bg.base` に重ねた地に対して 3:1 を保つ——ステージ済みの
  /// 下地を敷く行でも、明暗どちらの配色でも。
  @MainActor
  func testSyntaxTextOnChangedCharactersMeetsThreeToOne() throws {
    let looks = DiffStyle.changesLayeredSideLeft
    for name in [NSAppearance.Name.aqua, .darkAqua] {
      for (number, row) in looks.lineStyles.enumerated() {
        guard case .color(let rowGround)? = row.background else { continue }
        let style = looks.characterStyles[
          row.sign == "+" ? DiffStyle.addedCharacters : DiffStyle.removedCharacters]
        let grounds = [Theme.Color.bgBase, row.underlay, rowGround, style.background]
        let ground = try composited(grounds.compactMap { $0 }, in: name)
        let inks =
          [("本文", Theme.Color.editorText)]
          + Theme.Color.syntaxRoleColors.map { ("\($0)", style.roleColors[$0] ?? $1) }
        for (role, color) in inks {
          let ink = try composited([color], in: name)
          let ratio = OrbePalette.contrastRatio(ink, ground)
          XCTAssertGreaterThanOrEqual(
            ratio, 3,
            "\(name.rawValue) の行の見え方 \(number) で \(role) が 3 未満（\(String(format: "%.2f", ratio))）")
        }
      }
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
