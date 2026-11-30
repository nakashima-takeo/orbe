import Foundation
import XCTest

@testable import OrbeEditorCore

/// 要約付きの B 木を、ロープより大きく深い木（高さ 3〜4）で乱択に動かし、整数の配列の素朴な答えと比べる。壊れると
/// 1MB 級の文書（塊が千を超え、木が深い）でだけ本文や役割がずれ、保存した内容が面の本文と違う。
final class SummaryTreeTests: XCTestCase {
  /// 1 要素を 1 と数え、値の和も持つ要約。
  private struct Totals: TreeSummary {
    var count: Int
    var sum: Int

    static let zero = Totals(count: 0, sum: 0)

    static func + (lhs: Totals, rhs: Totals) -> Totals {
      Totals(count: lhs.count + rhs.count, sum: lhs.sum + rhs.sum)
    }
  }

  private struct Item: TreeElement {
    let value: Int
    var summary: Totals { Totals(count: 1, sum: value) }
  }

  /// 大きな削除と挿入（高さの違う部分木を繋ぐ経路・節が割れて根が伸びる経路を通る）を繰り返し、要素・位置の探索・前の和・
  /// 前向きの読みを配列と照合する。途中で取った写しは、その後の変更で変わらない。
  func testRandomReplacementsOnADeepTreeMatchAnArray() {
    var generator = SeededGenerator(seed: 23)
    var reference = Array(0..<30_000)
    var tree = SummaryTree(reference.map(Item.init))
    var next = reference.count
    var snapshots: [(tree: SummaryTree<Item>, values: [Int])] = []
    for step in 0..<1_500 {
      let lower = Int.random(in: 0...reference.count, using: &generator)
      let removed = Int.random(in: 0...min(3_000, reference.count - lower), using: &generator)
      let inserted = Int.random(
        in: 0...(reference.count > 60_000 ? 1_000 : 5_000), using: &generator)
      let values = Array(next..<(next + inserted))
      next += inserted
      reference.replaceSubrange(lower..<(lower + removed), with: values)
      tree.replaceSubrange(lower..<(lower + removed), with: values.map(Item.init))
      XCTAssertEqual(tree.count, reference.count)
      if step % 100 == 0 { snapshots.append((tree, reference)) }
      if step % 150 == 149 { assertMatches(tree, reference, &generator) }
    }
    for snapshot in snapshots {
      XCTAssertEqual(snapshot.tree.elements(from: 0).map(\.value), snapshot.values, "写しは変わらない")
    }
  }

  /// 打鍵のような小さな置き換え（1 つの葉の中で、根からその葉までの経路だけを写す変更）を深い木に繰り返し、要素の探索・
  /// 前の和と、見つけた要素の要約を配列と照合する。壊れると、節が子ごとに持つ数と要約が古いまま残り、探索が違う要素を
  /// 返す（文書の行の頭のオフセットや、行の段の数がずれる）。
  func testSmallReplacementsKeepTheLookupsInStep() {
    var generator = SeededGenerator(seed: 41)
    var reference = (0..<20_000).map { $0 % 5 }
    var tree = SummaryTree(reference.map(Item.init))
    for step in 0..<3_000 {
      let lower = Int.random(in: 0...reference.count, using: &generator)
      let removed = Int.random(in: 0...min(3, reference.count - lower), using: &generator)
      let values = (0..<Int.random(in: 0...3, using: &generator)).map { _ in
        Int.random(in: 0...4, using: &generator)
      }
      reference.replaceSubrange(lower..<(lower + removed), with: values)
      tree.replaceSubrange(lower..<(lower + removed), with: values.map(Item.init))
      if step % 300 == 299 { assertMatches(tree, reference, &generator) }
    }
  }

  /// 和が全体以上の位置を探すと、番号は要素の数、前の和は全体の和、要素の要約はゼロの要約になる。
  func testLocatingPastTheEndFindsNoElement() {
    let tree = SummaryTree([3, 0, 4].map(Item.init))
    let found = tree.locateElement(7, by: \.sum)
    XCTAssertEqual(found.index, 3)
    XCTAssertEqual(found.before, Totals(count: 3, sum: 7))
    XCTAssertEqual(found.summary, .zero)
  }

  private func assertMatches(
    _ tree: SummaryTree<Item>, _ reference: [Int], _ generator: inout SeededGenerator,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(tree.elements(from: 0).map(\.value), reference, file: file, line: line)
    XCTAssertEqual(tree.summary.count, reference.count, file: file, line: line)
    XCTAssertEqual(tree.summary.sum, reference.reduce(0, +), file: file, line: line)
    var sums = [0]
    for value in reference { sums.append(sums[sums.count - 1] + value) }
    for _ in 0..<50 {
      let index = Int.random(in: 0..<reference.count, using: &generator)
      XCTAssertEqual(tree[index].value, reference[index], "要素 \(index)", file: file, line: line)
      XCTAssertEqual(
        tree.prefix(upTo: index).sum, sums[index], "前の和 \(index)", file: file, line: line)
      XCTAssertEqual(
        Array(tree.elements(from: index).prefix(20).map(\.value)),
        Array(reference[index..<min(reference.count, index + 20)]), file: file, line: line)
      let position = Int.random(in: 0..<sums[sums.count - 1], using: &generator)
      let expected = sums.lastIndex { $0 <= position }!
      let found = tree.locate(position, by: \.sum)
      XCTAssertEqual(found.index, expected, "和 \(position) を含む要素", file: file, line: line)
      XCTAssertEqual(found.before.sum, sums[expected], file: file, line: line)
      let element = tree.locateElement(position, by: \.sum)
      XCTAssertEqual(element.index, expected, "和 \(position) を含む要素", file: file, line: line)
      XCTAssertEqual(element.before, found.before, file: file, line: line)
      XCTAssertEqual(
        element.summary, Item(value: reference[expected]).summary, "見つけた要素の要約",
        file: file, line: line)
      let counted = tree.locateElement(index, by: \.count)
      XCTAssertEqual(counted.index, index, "数 \(index) を含む要素", file: file, line: line)
      XCTAssertEqual(counted.before.sum, sums[index], file: file, line: line)
    }
    let start = Int.random(in: 0..<reference.count, using: &generator)
    var indices: [Int] = []
    var before: [Int] = []
    var values: [Int] = []
    tree.visit(
      entering: { before, span in before.count + span.count > start },
      { index, sum, item in
        indices.append(index)
        before.append(sum.sum)
        values.append(item.value)
        return indices.count < 200
      })
    let last = min(reference.count, start + 200)
    XCTAssertEqual(indices, Array(start..<last), "枝を刈って訪れた番号", file: file, line: line)
    XCTAssertEqual(before, Array(sums[start..<last]), "訪れた要素の前の和", file: file, line: line)
    XCTAssertEqual(values, Array(reference[start..<last]), "false で止まる", file: file, line: line)
  }
}
