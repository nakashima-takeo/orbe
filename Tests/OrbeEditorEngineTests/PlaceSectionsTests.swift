import XCTest

@testable import OrbeEditorEngine

/// 区画の列と上端と高さを、写さずに持ち回る仕組み——最後に出したときの上端と高さ（今の覚えに、出した後に変えた区画の前の
/// 高さを重ねて引く）と、描画スレッドが引き取る区画の列の変化（丸ごと置き換える列と、置き直した区画）。
///
/// 壊れると何が起きるか: 区画の高さが変わった直後のスクロールで見えている先頭がずれる、描画スレッドの区画の列が main と
/// 食い違って区画が別の位置や別の中身で描かれる。
final class PlaceSectionsTests: XCTestCase {
  /// 今の覚えに出した後の変化を重ねて引いた上端と、見えている上端に掛かる区画は、出したときの高さで作り直した覚えと同じ。
  /// 出したときの覚えを丸ごと持った後も同じ。
  func testCommittedGeometryOverTheCurrentMatchesOneBuiltAtOnce() {
    let heights: [Double] = (0..<41).map { Double(($0 * 7) % 11) * 10.25 }
    let built = StackGeometry(heights: heights, scale: 2)
    var now = built
    var committed = CommittedGeometry()
    for (index, height) in [(3, 0.0), (17, 400), (3, 55), (0, 12.5), (40, 90), (22, 0)] {
      committed.noteChange(of: index, from: now.setHeight(height, of: index))
    }
    XCTAssertNotEqual(now.top(41), built.top(41), "前提: 今の覚えは出したときと違う")
    assertMatches(committed, now: now, built: built, "重ねて引く")
    committed.keep(now)
    XCTAssertNotNil(committed.whole, "前提: 出したときの覚えを丸ごと持つ")
    assertMatches(committed, now: now, built: built, "丸ごと持つ")
  }

  /// 描画スレッドは、まだ引き取っていない変化をまとめて引き取る——丸ごと置き換えた列の後に置き直した区画を当て、丸ごと
  /// 置き換えればそれより前の変化を捨てる。同じ区画を何度置き直しても、溜まるのは最後の 1 つ。面を持たない区画の高さは
  /// その場で上端と高さに当て、面を持つ区画は番号を覚える。
  func testThePlaceSlotReceivesReplacementsAndPatchesInOrder() {
    let slot = PlaceSlot(id: 0, scroll: ScrollBox(), box: PlaceBox(), notify: {})
    var material = PlaceMaterial()
    material.place(.changed([(0, Self.space(10))]))
    material.place(.whole([Self.space(10), Self.space(20), Self.surface(5), Self.space(40)]))
    material.place(.changed([(1, Self.space(25))]))
    material.place(.changed([(3, Self.surface(6)), (1, Self.space(30))]))
    XCTAssertEqual(material.placedSections.count, 2, "同じ区画の置き直しは最後の 1 つだけ溜まる")
    slot.receive(&material)
    XCTAssertNil(material.replacedSections, "引き取った後は置き換える列が残らない")
    XCTAssertTrue(material.placedSections.isEmpty, "引き取った後は置き直した区画が残らない")
    XCTAssertEqual(slot.sections.map { $0.height { _ in 100 } }, [10, 30, 100, 100])
    XCTAssertEqual(slot.surfaceIndices, [2, 3])
    XCTAssertNil(slot.geometry, "丸ごと置き換えた後は、次のコマで全部を測る")

    slot.geometry = StackGeometry(heights: [10, 30, 100, 100], scale: 2)
    material.place(.changed([(2, Self.space(70)), (0, Self.space(15))]))
    slot.receive(&material)
    XCTAssertEqual(slot.surfaceIndices, [3])
    XCTAssertEqual(slot.geometry?.top(3) ?? 0, 15 + 30 + 70, accuracy: 0.001, "面を持たない区画の高さはその場で当てる")
  }

  private func assertMatches(
    _ committed: CommittedGeometry, now: StackGeometry, built: StackGeometry, _ label: String
  ) {
    for index in 0...built.count {
      XCTAssertEqual(committed.top(index, now: now), built.top(index), "\(label): 区画 \(index) の上端")
    }
    for y in stride(from: -10.0, through: built.total + 10, by: 3.5) {
      XCTAssertEqual(
        committed.section(at: y, now: now), built.sections(from: y, to: y).lowerBound,
        "\(label): y=\(y) に掛かる区画")
    }
  }

  private static func space(_ height: Double) -> PlaceSection {
    PlaceSection(band: 0, header: nil, body: .space(height))
  }

  private static func surface(_ id: Int) -> PlaceSection {
    PlaceSection(band: 0, header: nil, body: .surface(id))
  }
}
