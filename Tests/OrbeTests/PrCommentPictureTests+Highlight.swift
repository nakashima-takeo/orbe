import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// スレッドの絵の強調表示——ジャンプ先の強調の間だけ外側の輪・強調枠・強調影が付き、解除で通常枠へ戻る。
///
/// 壊れると何が起きるか。未解決スレッドや未送信コメントから飛んだ直後に、どのスレッドが対象か視認できない・時間が経っても
/// 強調の輪が残る。
extension PrCommentPictureTests {
  /// スレッドを強調している間は外側の輪・内側の強調枠・強調の影が付き、強調を下ろすと通常枠へ戻る。
  func testHighlightedThreadAddsOuterRingAndAccentBorder() throws {
    let thread = zone([comment("c1", pending: false)])
    thread.language = .ja
    let normal = thread.picture(width: 600)
    let normalBoxes =
      normal.layers.first?.layer.elements.compactMap { element -> ZoneBox? in
        if case .box(let box) = element { box } else { nil }
      } ?? []
    let normalOuter = try XCTUnwrap(normalBoxes.first { $0.fill != nil })

    thread.isHighlighted = true
    let lit = thread.picture(width: 600)
    let litBoxes =
      lit.layers.first?.layer.elements.compactMap { element -> ZoneBox? in
        if case .box(let box) = element { box } else { nil }
      } ?? []
    let ring = Theme.Layout.editorPrThreadHighlightRing
    XCTAssertTrue(
      litBoxes.contains { $0.frame == normalOuter.frame.insetBy(dx: -ring, dy: -ring) },
      "箱の外側に強調の輪が置かれる")
    let litOuter = try XCTUnwrap(litBoxes.first { $0.fill != nil })
    XCTAssertEqual(litOuter.stroke?.width, Theme.Layout.editorPrThreadHighlightStroke)
    XCTAssertEqual(litOuter.shadow?.blur, Theme.Layout.editorPrThreadHighlightShadowBlur)

    thread.isHighlighted = false
    let cleared = thread.picture(width: 600)
    let clearedBoxes =
      cleared.layers.first?.layer.elements.compactMap { element -> ZoneBox? in
        if case .box(let box) = element { box } else { nil }
      } ?? []
    XCTAssertEqual(clearedBoxes.count, normalBoxes.count, "強調を下ろせば外側の輪は消える")
    let clearedOuter = try XCTUnwrap(clearedBoxes.first { $0.fill != nil })
    XCTAssertEqual(clearedOuter.stroke?.width, normalOuter.stroke?.width)
  }
}
