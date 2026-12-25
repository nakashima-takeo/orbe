import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension PrCommentPictureTests {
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
