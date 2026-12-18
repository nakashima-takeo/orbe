import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 面の並びの区画の置き直し——列の中の区画を id で置き直す仕事は、置き直す区画の数に比例し、列の長さに依らない。スクロールの
/// 1 歩（区画 1 つぶん進み、外れた区画を空きにして、近づいた区画に面を載せる）で、区画の id のハッシュを取る回数と、id を
/// 比べて同じだった回数と、絵を問う回数と、高さを測り直す区画は、区画が 50 でも 5,000 でも同じ（表の中で別の id と衝突して
/// 比べた回数は、表の大きさで揺れるので数えない）。並びは幅 800・高さ 200 で、区画は見出し（高さ 20）と、高さ 100 の空きか面。
///
/// 壊れると何が起きるか: 変更ファイルが数千ある差分の一覧で、スクロールの 1 歩ごとに全部の区画を引き直し・比べ直し、
/// スクロールが固まる。
@MainActor
final class SurfaceStackUpdateTests: EngineTestCase {
  func testAStepDoesTheSameWorkForAShortAndALongList() throws {
    let short = try stepWork(sections: 50)
    let long = try stepWork(sections: 5_000)
    XCTAssertGreaterThan(short.hashes, 0, "前提: 1 歩で区画の id を引く")
    XCTAssertEqual(long, short, "1 歩の仕事は列の長さに依らない")
    XCTAssertEqual(short.remeasured, [10, 12], "高さを測り直すのは置き直した区画だけ")
    XCTAssertEqual(short.placed, [10, 12], "描画スレッドへ渡し直すのは置き直した区画だけ")
  }

  func testUpdatingASectionKeepsTheOthersAndTheirPositions() throws {
    let a = try openForStack((0..<30).map { "let a\($0) = \($0)" }.joined(separator: "\n"))
    let stack = makeStack()
    stack.setSections(
      (0..<4).map { StackSection(id: $0, body: .space(estimatedHeight: 100)) },
      layout: StackLayout())
    stack.flush()

    stack.updateSections([StackSection(id: 1, body: .surface(a.surface))], layout: StackLayout())
    stack.flush()
    XCTAssertEqual(
      stack.sectionIDs.map(\.id), [0, 1, 2, 3].map(AnyHashable.init), "列の順と、ほかの区画は変わらない")
    XCTAssertTrue(a.surface.place === stack.place, "置き直した区画の面は並びに載る")
    XCTAssertEqual(stack.geometry.top(2), 100 + 30 * 18, accuracy: 0.001, "下の区画は、置き直した区画の高さだけずれる")
    XCTAssertEqual(stack.geometry.total, 100 + 30 * 18 + 200, accuracy: 0.001)

    stack.updateSections(
      [StackSection(id: 1, body: .space(estimatedHeight: 100))], layout: StackLayout())
    XCTAssertNil(a.surface.place, "空きにした区画の面は並びから外れる")
    XCTAssertEqual(stack.geometry.top(2), 100 + 30 * 18, accuracy: 0.001, "空きは面の最後の高さを保つ")
  }

  /// 列を丸ごと置く（区画 1 つが抜ける）仕事は、新しい列の区画ごとに id のハッシュを 1 回求める分だけ列の長さに比例し、
  /// id を比べる回数は列の長さに依らない（前の列と照らすのは、引き継ぐものを持つ区画だけ）。
  func testReplacingTheListHashesEachIDOnce() throws {
    let short = try listWork(sections: 50)
    let long = try listWork(sections: 5_000)
    XCTAssertEqual(long.hashes - 5_000, short.hashes - 50, "区画ごとに 1 回を除けば、ハッシュの回数は列の長さに依らない")
    XCTAssertEqual(long.matches, short.matches, "id を比べる回数は列の長さに依らない")
    XCTAssertEqual(long.pictures, 0, "残る区画の見出しは問い直さない")
  }

  /// 空きの区画の高さは、その id の区画が列に居続けた間に中身を持っていたときの最後の高さで、列から外れて戻った id は
  /// 見積もりの高さから始まる。
  func testASpaceKeepsTheLastHeightOnlyWhileItsIDStaysInTheList() throws {
    let a = try openForStack((0..<30).map { "let a\($0) = \($0)" }.joined(separator: "\n"))
    let stack = makeStack()
    func list(_ body: StackSection.Body?) -> [StackSection] {
      [StackSection(id: "top", body: .space(estimatedHeight: 50))]
        + (body.map { [StackSection(id: "a", body: $0)] } ?? [])
        + [StackSection(id: "end", body: .space(estimatedHeight: 50))]
    }
    stack.setSections(list(.surface(a.surface)), layout: StackLayout())
    stack.flush()
    stack.setSections(list(StackSection.Body.none), layout: StackLayout())
    stack.setSections(list(.space(estimatedHeight: 100)), layout: StackLayout())
    XCTAssertEqual(stack.geometry.top(2), 50 + 30 * 18, accuracy: 0.001, "畳んで戻した空きは面の最後の高さ")

    stack.setSections(list(nil), layout: StackLayout())
    stack.setSections(list(.space(estimatedHeight: 100)), layout: StackLayout())
    XCTAssertEqual(stack.geometry.top(2), 150, accuracy: 0.001, "列から外れて戻った空きは見積もりの高さ")
  }

  func testGeometryUpdatedSectionBySectionMatchesOneBuiltAtOnce() {
    let heights: [Double] = (0..<37).map { Double(($0 * 7) % 11) * 10.25 }
    var updated = StackGeometry(heights: Array(repeating: 40, count: heights.count), scale: 2)
    for (index, height) in heights.enumerated().reversed() { updated.setHeight(height, of: index) }
    let built = StackGeometry(heights: heights, scale: 2)
    for index in 0...heights.count {
      XCTAssertEqual(updated.top(index), built.top(index), "区画 \(index) の上端")
    }
    for y in stride(from: -10.0, through: built.total + 10, by: 13) {
      XCTAssertEqual(
        updated.sections(from: y, to: y + 50), built.sections(from: y, to: y + 50), "y=\(y) に掛かる区画")
    }
    XCTAssertEqual(
      StackGeometry(heights: [10.3, 10.3, 5], scale: 2).top(2), 21, "上端は、装置の画素に揃えた上の区画の高さの和")
  }

  /// 区画の見出しの置き場所——見えている先頭の区画の見出しは上端に留まり、次の区画に押し出される。最後の区画は下に押し出す
  /// 区画を持たないので、見出しは区画の上端（並びの下端の外でも）に置く。境の当たりは見出しの下から。
  func testPlacementSticksHeadersAndLeavesTheLastOneAtItsTop() {
    let geometry = StackGeometry(heights: [100, 100], scale: 2)
    let stuck = geometry.placement(of: 0, header: 20, position: 30)
    XCTAssertEqual(stuck.headerTop, 0, "上へ過ぎた区画の見出しは上端に留まる")
    XCTAssertTrue(stuck.stuck)
    XCTAssertEqual(stuck.bodyTop, 20, "中身は留まった見出しの下から")
    let pushed = geometry.placement(of: 0, header: 20, position: 90)
    XCTAssertEqual(pushed.headerTop, -10, "次の区画の上端に押し出される")
    let last = geometry.placement(of: 1, header: 20, position: -95)
    XCTAssertEqual(last.headerTop, 195, "最後の区画の見出しは区画の上端に")
    XCTAssertFalse(last.stuck)
    XCTAssertEqual(last.bottom, .infinity, "最後の区画は下に押し出す区画を持たない")
    XCTAssertTrue(last.hitsHeader(200, header: 20))
    XCTAssertFalse(last.hitsHeader(190, header: 20))
  }

  // MARK: - 足場
  // MARK: - 足場

  private func makeStack() -> MetalSurfaceStack {
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    stack.viewStateDidChange(
      size: CGSize(width: 800, height: 200), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    return stack
  }

  /// `count` 個の区画の並びを区画 10 の頭まで送って（区画 10 に面を載せて）から、1 歩——区画 11 の頭へ送り、区画 10 を空きに
  /// して区画 12 に面を載せて出す——の間の仕事を数える。
  private func stepWork(sections count: Int) throws -> StepWork {
    let a = try openForStack((0..<3).map { "let a\($0) = \($0)" }.joined(separator: "\n"))
    let b = try openForStack((0..<3).map { "let b\($0) = \($0)" }.joined(separator: "\n"))
    let counter = IDCounter()
    let zones = (0..<count).map { _ in BoxZone(height: 20) }
    func section(_ index: Int, _ body: StackSection.Body) -> StackSection {
      StackSection(
        id: CountedID(index: index, counter: counter),
        header: StackSection.Header(zone: zones[index], height: 20), body: body)
    }
    let stack = makeStack()
    stack.setSections(
      (0..<count).map {
        section($0, $0 == 10 ? .surface(a.surface) : .space(estimatedHeight: 100))
      },
      layout: StackLayout())
    stack.scroll(toSection: CountedID(index: 10, counter: counter))
    stack.flush()
    let painted = zones.map(\.widths.count).reduce(0, +)
    counter.reset()

    stack.scroll(toSection: CountedID(index: 11, counter: counter))
    stack.updateSections(
      [section(10, .space(estimatedHeight: 100)), section(12, .surface(b.surface))],
      layout: StackLayout())
    let remeasured = stack.unmeasured
    let placed = stack.unplaced
    stack.flush()
    XCTAssertTrue(
      stack.visibleSections.first == AnyHashable(CountedID(index: 11, counter: counter)),
      "前提: 区画 11 の頭へ進む")
    XCTAssertTrue(b.surface.place === stack.place, "前提: 区画 12 に面が載る")
    return StepWork(
      hashes: counter.hashes, matches: counter.matches,
      pictures: zones.map(\.widths.count).reduce(0, +) - painted, remeasured: remeasured,
      placed: placed)
  }

  /// `count` 個の区画の並びを出してから、区画 `count / 2` を抜いた列を丸ごと置いて出す間の仕事を数える。
  private func listWork(sections count: Int) throws -> StepWork {
    let counter = IDCounter()
    let zones = (0..<count).map { _ in BoxZone(height: 20) }
    let list = (0..<count).map {
      StackSection(
        id: CountedID(index: $0, counter: counter),
        header: StackSection.Header(zone: zones[$0], height: 20), body: .space(estimatedHeight: 100)
      )
    }
    let stack = makeStack()
    stack.setSections(list, layout: StackLayout())
    stack.flush()
    let painted = zones.map(\.widths.count).reduce(0, +)
    counter.reset()

    var dropped = list
    dropped.remove(at: count / 2)
    stack.setSections(dropped, layout: StackLayout())
    stack.flush()
    XCTAssertEqual(stack.sections.count, count - 1, "前提: 区画 1 つが抜ける")
    return StepWork(
      hashes: counter.hashes, matches: counter.matches,
      pictures: zones.map(\.widths.count).reduce(0, +) - painted, remeasured: nil, placed: nil)
  }
}

/// 1 歩の仕事——区画の id のハッシュを取った回数と、比べて同じだった回数、絵を問うた回数、高さを測り直す区画と描画スレッドへ
/// 渡し直す区画（nil なら全部）。
private struct StepWork: Equatable {
  let hashes: Int
  let matches: Int
  let pictures: Int
  let remeasured: Set<Int>?
  let placed: Set<Int>?
}

/// ハッシュを取った回数と、比べて同じだった回数を数える区画の id。
private struct CountedID: Hashable {
  let index: Int
  let counter: IDCounter

  static func == (lhs: CountedID, rhs: CountedID) -> Bool {
    guard lhs.index == rhs.index else { return false }
    lhs.counter.matches += 1
    return true
  }

  func hash(into hasher: inout Hasher) {
    counter.hashes += 1
    hasher.combine(index)
  }
}

private final class IDCounter {
  var hashes = 0
  var matches = 0

  func reset() {
    hashes = 0
    matches = 0
  }
}
