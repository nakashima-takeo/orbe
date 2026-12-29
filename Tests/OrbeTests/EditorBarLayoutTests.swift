import XCTest

@testable import Orbe

@MainActor
final class EditorBarLayoutTests: OrbeTestCase {
  private static let spacing: CGFloat = 6

  private struct Part {
    let declaration: EditorBarPart
    let faces: [CGFloat]
  }

  private func widths(_ parts: [Part], _ available: CGFloat) -> [CGFloat?] {
    EditorBarLayout.slots(
      parts: parts.map(\.declaration), minimums: parts.map { $0.faces[0] },
      available: available, spacing: Self.spacing
    ) { index, offered in
      parts[index].faces.last { $0 <= offered } ?? parts[index].faces[0]
    }
    .map { $0?.width }
  }

  func testNarrowingTheBarYieldsInTheYieldOrderWhileTheUnyieldingPartsStay() {
    let parts = [
      Part(declaration: EditorBarPart(), faces: [26]),
      Part(declaration: EditorBarPart(grows: .itemWide), faces: [40, 120, 200]),
      Part(declaration: EditorBarPart(drops: .chip, grows: .chipWide), faces: [60, 150]),
      Part(declaration: EditorBarPart(side: .trailing, drops: .hint), faces: [100]),
      Part(declaration: EditorBarPart(side: .trailing, grows: .actionDetail), faces: [80, 180]),
    ]
    XCTAssertEqual(widths(parts, 686), [26, 200, 150, 100, 180], "全部が収まれば、全部が広い姿")
    XCTAssertEqual(widths(parts, 685), [26, 200, 150, nil, 180], "最初に案内が落ちる")
    XCTAssertEqual(widths(parts, 579), [26, 200, 150, nil, 80], "次に右端のボタンの添え書き")
    XCTAssertEqual(widths(parts, 479), [26, 200, 60, nil, 80], "次に中ほどの札の広い姿")
    XCTAssertEqual(widths(parts, 389), [26, 120, 60, nil, 80], "次に今の項目の親のパス")
    XCTAssertEqual(widths(parts, 309), [26, 40, 60, nil, 80], "次に今の項目の名前の全体")
    XCTAssertEqual(widths(parts, 229), [26, 40, nil, nil, 80], "最後に中ほどの札まるごと")
    XCTAssertEqual(widths(parts, 100), [26, 40, nil, nil, 80], "落とさない部品は、最小の幅で残る")
  }

  func testAPartThatDoesNotFitLeavesTheRestToTheLaterParts() {
    let longPath = [
      Part(declaration: EditorBarPart(), faces: [26]),
      Part(declaration: EditorBarPart(grows: .itemWide), faces: [40, 120, 600]),
      Part(declaration: EditorBarPart(side: .trailing, drops: .hint), faces: [100]),
    ]
    XCTAssertEqual(widths(longPath, 400), [26, 120, 100], "親のパスが収まらなくても、案内は出る")

    let wideChip = [
      Part(declaration: EditorBarPart(), faces: [26]),
      Part(declaration: EditorBarPart(drops: .chip), faces: [300]),
      Part(declaration: EditorBarPart(side: .trailing, drops: .hint), faces: [100]),
    ]
    XCTAssertEqual(widths(wideChip, 200), [26, nil, 100], "中ほどの札が収まらなくても、案内は出る")
  }

  func testWhenTheChipDropsTheNameThatYieldedEarlierWidensAgain() {
    let parts = [
      Part(declaration: EditorBarPart(), faces: [26]),
      Part(
        declaration: EditorBarPart(grows: .itemWide),
        faces: Array(stride(from: 40, through: 400, by: 1))),
      Part(declaration: EditorBarPart(drops: .chip), faces: [60]),
    ]
    XCTAssertEqual(widths(parts, 144), [26, 40, 60], "札が入れば、名前は最小の幅")
    XCTAssertEqual(widths(parts, 143), [26, 105, nil], "札が落ちれば、札と間隔の分だけ名前が広がる")
  }
}
