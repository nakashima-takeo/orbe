import AppKit
import XCTest

@testable import Orbe

/// 明るい配色のエディター面で、控えめな文字と、待ち（修正依頼・実行中など）を示す文字が、`bg.base` の地に対して
/// WCAG AA（4.5:1）を保つこと（design-system.md §3）。左の列のように `bg.base` に色を重ねた地は測らない。
final class EditorTextContrastTests: OrbeTestCase {
  func testLightMutedAndWaitingTextMeetAAOnBgBase() throws {
    let ground = try lightHex(Theme.Color.bgBase)
    let texts = [
      ("editor.muted", Theme.Color.editorMuted), ("editor.waiting", Theme.Color.editorWaiting),
    ]
    for (name, color) in texts {
      let ratio = OrbePalette.contrastRatio(try lightHex(color), ground)
      XCTAssertGreaterThanOrEqual(
        ratio, 4.5, "light の \(name) が bg.base に対し AA 4.5 未満（\(String(format: "%.2f", ratio))）")
    }
  }

  /// light の外観で解決した不透明の色を 0xRRGGBB にする。半透明の色は背景と合成するまでコントラスト比が決まらないので、
  /// ここでテストを失敗させる。
  private func lightHex(_ color: NSColor) throws -> Int {
    var resolved: NSColor?
    NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
      resolved = color.usingColorSpace(.sRGB)
    }
    let srgb = try XCTUnwrap(resolved)
    XCTAssertEqual(srgb.alphaComponent, 1, "不透明の色だけを測る")
    let channel = { (value: CGFloat) in Int((value * 255).rounded()) }
    return channel(srgb.redComponent) << 16 | channel(srgb.greenComponent) << 8
      | channel(srgb.blueComponent)
  }
}
