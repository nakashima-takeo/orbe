import Foundation
import TreeSitter
import XCTest

@testable import OrbeEditorCore

final class SyntaxLayersTests: XCTestCase {
  let registry = LanguageRegistry(queriesRoot: Queries.root)

  func testInjectionsFollowEachEdit() throws {
    let markdown =
      "# T\n\ntext `code` and <kbd>K</kbd> here\n\n```js\nconst Foo = 1; // c\n```\n\n"
      + "```\ndef f(x):\n    return 1\n```\n\n```pytho\nclass C: pass\n```\n\nafter *em* <b>b</b>\n\n# End\n"
    let tagged =
      "const a = html`<div>${v}</div>`;\n"
      + "const b = html`<style>p { color: blue; }</style><script>let y = 1;</script>`;\n"
    let unclosed = "const a = html`<p>x</p><script>let y = 1;`;\nconst b = 1;\n"
    let split =
      "const a = html`<style>`;\nconst b = 1;\nconst c = html`p { color: red; }</style>`;\n"
    let cases = [
      EditCase("js の言語名を消す", .markdown, markdown, "js\nconst", 2, ""),
      EditCase("js → py に替える", .markdown, markdown, "js\nconst", 2, "py"),
      EditCase("開きのフェンスを消す", .markdown, markdown, "```js", 3, ""),
      EditCase("閉じのフェンスを消す", .markdown, markdown, "```\n\n```\ndef", 3, ""),
      EditCase("前にフェンスの行を足す", .markdown, markdown, "# T", 0, "```\n"),
      EditCase("見出しの # を消す", .markdown, markdown, "# T", 2, ""),
      EditCase("インラインの ` を消す", .markdown, markdown, "`code", 1, ""),
      EditCase("段落の頭を編集しても、末尾の <kbd> の層が残る", .markdown, markdown, "text `", 0, "x"),
      EditCase("段落の末尾を編集しても、頭の code の層が残る", .markdown, markdown, " here", 5, ""),
      EditCase("言語なし → python", .markdown, markdown, "```\ndef", 3, "```python"),
      EditCase("言語名を 1 字ずつ書き足す（p）", .markdown, markdown, "```\ndef", 3, "```p"),
      EditCase("未知 → 既知（pytho → python）", .markdown, markdown, "pytho\n", 5, "python"),
      EditCase("文書の末尾の見出しを行ごと消す", .markdown, markdown, "# End\n", 6, ""),
      EditCase(
        "タグを書き換えて束ねた html の部分が消えると、中の style・script の層も消える", .javascript, tagged,
        "html`<style>", 0, "x"),
      EditCase(
        "閉じていない script の後ろに、束ねた html の部分を足す", .javascript, unclosed, "const b = 1;", 12,
        "const c = html`let z = 2;</script>`;"),
      EditCase(
        "束ねた html の部分を行ごと消すと、離れた残りの部分の構文が変わる", .javascript, split,
        "const a = html`<style>`;\n", 25, ""),
    ]
    for edit in cases {
      let rules = try XCTUnwrap(registry.rules(for: edit.language))
      let tracker = Tracker(TextRope(edit.source), rules: rules, registry: registry)
      tracker.settle()
      let at = (edit.source as NSString).range(of: edit.anchor)
      XCTAssertNotEqual(at.location, NSNotFound, "前提: \(edit.name)")
      tracker.apply(
        TextEdit(
          range: NSRange(location: at.location, length: edit.removed), replacement: edit.inserted))
      tracker.settle()
      let fresh = Tracker(tracker.text, rules: rules, registry: registry)
      fresh.settle()
      XCTAssertEqual(tracker.compare(with: fresh), .same, edit.name)
    }
  }

  func testAChildSpanningAGapOfItsCombinedParentSettles() throws {
    let rules = try XCTUnwrap(registry.rules(for: SyntaxLanguage.javascript))
    let gap = "const s = \"" + String(repeating: "x", count: SyntaxLayers.block * 2) + "\";\n"
    let source =
      "const a = html`<style>a { color: red; }`;\n\(gap)const b = html`p { color: blue; }</style>`;\n"
    let tracker = Tracker(TextRope(source), rules: rules, registry: registry)
    tracker.settle()
    let at = (source as NSString).range(of: "p { color").location
    tracker.apply(TextEdit(range: NSRange(location: at, length: 0), replacement: "q "))
    tracker.settle()
    let fresh = Tracker(tracker.text, rules: rules, registry: registry)
    fresh.settle()
    XCTAssertEqual(tracker.compare(with: fresh), .same)
  }

  func parsed(_ source: String, _ language: SyntaxLanguage) throws -> SyntaxLayers {
    let layers = SyntaxLayers(
      rules: try XCTUnwrap(registry.rules(for: language)), registry: registry,
      cancellation: SyntaxCancellation())
    layers.parseAll(TextRope(source))
    return layers
  }
}

private struct EditCase {
  let name: String
  let language: SyntaxLanguage
  let source: String
  let anchor: String
  let removed: Int
  let inserted: String

  init(
    _ name: String, _ language: SyntaxLanguage, _ source: String, _ anchor: String, _ removed: Int,
    _ inserted: String
  ) {
    self.name = name
    self.language = language
    self.source = source
    self.anchor = anchor
    self.removed = removed
    self.inserted = inserted
  }
}

final class Tracker {
  enum Comparison: Equatable {
    case same
    case diverged
    case different(String)
  }

  let layers: SyntaxLayers
  private(set) var text: TextRope
  private var roles: RoleRuns
  private var stale: IndexSet
  private var log = EditLog()

  init(_ text: TextRope, rules: GrammarRules, registry: LanguageRegistry) {
    layers = SyntaxLayers(rules: rules, registry: registry, cancellation: SyntaxCancellation())
    self.text = text
    layers.parseAll(text)
    roles = RoleRuns(length: text.length)
    stale = IndexSet(integersIn: 0..<text.length)
  }

  @discardableResult
  func apply(_ edit: TextEdit) -> TextEdit {
    let removed = text.substring(edit.range)
    let start = text.point(at: edit.range.location)
    let oldEnd = text.point(at: NSMaxRange(edit.range))
    text.replace(edit.range, with: edit.replacement)
    let newEnd = text.point(at: NSMaxRange(edit.newRange))
    let record = log.append(edit, at: EditSpan(start: start, oldEnd: oldEnd, newEnd: newEnd))
    roles.apply(edit)
    stale = edit.track(stale)
    for range in layers.apply([record], text: text).rangeView {
      let first = text.lineStart(text.row(containing: min(range.lowerBound, text.length)))
      let last = text.lineEnd(text.row(containing: max(0, min(range.upperBound, text.length) - 1)))
      if first < last { stale.insert(integersIn: first..<last) }
    }
    stale.formUnion(layers.takeInvalidated())
    return TextEdit(range: edit.newRange, replacement: removed)
  }

  func settle(shown: Range<Int>? = nil) {
    for _ in 0..<10_000 {
      let part =
        shown.map { stale.intersection(IndexSet(integersIn: $0)).rangeView.first }
        ?? stale.rangeView.first
      guard let part else { return }
      let block = (part.lowerBound / SyntaxLayers.block + 1) * SyntaxLayers.block
      let target = part.lowerBound..<min(part.upperBound, block)
      let spans = layers.roles(in: NSRange(target))
      stale.formUnion(layers.takeInvalidated())
      roles.replace(NSRange(target), with: spans)
      stale.remove(integersIn: target)
    }
    XCTFail("作り直しが止まらない")
  }

  func role(at offset: Int) -> SyntaxRole? {
    roles.roles(in: NSRange(location: offset, length: 1)).first?.role
  }

  func assertNoSyntaxErrors(file: StaticString = #filePath, line: UInt = #line) {
    if let invalid = layers.allLayers.first(where: { $0.layer.tree?.hasError != false }) {
      let layer = Self.describe(invalid, textLength: text.length).layer
      XCTFail("構文木の欠落または構文エラー（\(layer)）", file: file, line: line)
    }
  }

  func compare(with fresh: Tracker) -> Comparison {
    let mine = layerTrees()
    let theirs = fresh.layerTrees()
    var diverged = IndexSet()
    for (layer, trees) in mine {
      guard let others = theirs[layer], trees.map(\.tree).sorted() != others.map(\.tree).sorted()
      else { continue }
      guard others.contains(where: \.hasError) else {
        return .different("誤りの無い本文で構文木が違う: \(layer)")
      }
      for tree in others where tree.hasError { diverged.formUnion(tree.coverage) }
    }
    let all = NSRange(location: 0, length: text.length)
    let tracked = perUnit(roles.roles(in: all))
    let rebuilt = perUnit(fresh.roles.roles(in: all))
    var comparison = Comparison.same
    for first in tracked.indices where tracked[first] != rebuilt[first] {
      if diverged.contains(first) {
        comparison = .diverged
        continue
      }
      let lower = max(0, first - 30)
      let around = text.substring(NSRange(location: lower, length: min(60, text.length - lower)))
      return .different(
        "\(first) 字目の役割: 追った \(String(describing: tracked[first])) ≠ 新しく "
          + "\(String(describing: rebuilt[first])) 「\(around)」")
    }
    let mineSet = Set(mine.keys)
    let theirSet = Set(theirs.keys)
    guard mineSet != theirSet else { return comparison }
    let full = IndexSet(integersIn: 0..<text.length)
    let unmatched = mineSet.symmetricDifference(theirSet).flatMap { mine[$0] ?? theirs[$0] ?? [] }
    guard
      unmatched.contains(where: {
        $0.coverage.isEmpty ? diverged != full : !$0.coverage.isSubset(of: diverged)
      })
    else { return .diverged }
    return .different(
      "層: 追った側だけ \(mineSet.subtracting(theirSet).sorted()) "
        + "新しく解いた側だけ \(theirSet.subtracting(mineSet).sorted())")
  }

  private func perUnit(_ spans: [HighlightSpan]) -> [SyntaxRole?] {
    var result = [SyntaxRole?](repeating: nil, count: text.length)
    for span in spans {
      for offset in span.range.location..<NSMaxRange(span.range) { result[offset] = span.role }
    }
    return result
  }

  private struct LayerTree {
    let layer: String
    let tree: String
    let hasError: Bool
    let coverage: IndexSet
  }

  private func layerTrees() -> [String: [LayerTree]] {
    let trees = layers.allLayers.map { Self.describe($0, textLength: text.length) }
    return Dictionary(grouping: trees, by: \.layer)
  }

  private static func describe(_ placed: Placed, textLength: Int) -> LayerTree {
    let ranges = placed.layer.includedRanges.map {
      (placed.origin + Int($0.start_byte) / 2)..<(placed.origin + Int($0.end_byte) / 2)
    }
    var coverage = ranges.reduce(into: IndexSet()) { $0.insert(integersIn: $1) }
    if placed.layer.depth == 0 {
      coverage = IndexSet(integersIn: 0..<textLength)
    } else if coverage.isEmpty {
      coverage = IndexSet(integersIn: placed.origin..<(placed.origin + placed.layer.extent))
    }
    let combined = placed.layer.isCombined ? " 束ねた" : ""
    let layer = "\(placed.layer.depth) \(placed.layer.rules.grammar)\(combined) \(ranges)"
    guard let tree = placed.layer.tree, let string = ts_node_string(tree.root) else {
      return LayerTree(layer: layer, tree: "", hasError: false, coverage: coverage)
    }
    defer { free(string) }
    return LayerTree(
      layer: layer, tree: String(cString: string), hasError: tree.hasError, coverage: coverage)
  }
}
