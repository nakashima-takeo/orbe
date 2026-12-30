import Foundation
import OrbeTestSupport
import XCTest

@testable import OrbeEditorCore

extension SyntaxLayersTests {
  private static let randomEditSeeds: [UInt64] = [1, 2]

  private static let markdown = RandomEditInput(
    .markdown,
    unit:
      "# Title\n\nSome *em* and `code` <b>b</b> <kbd>⌘</kbd> text.\n> quote `q`\n> more *x*\n\n```js\n"
      + "const a = `x${1}`; // c\n```\n\n```\ndef f():\n    return 1\n```\n\n```swift\nlet v = 1\n```\n\n"
      + "- item **b**\n  cont\n\n<div>\nhtml\n</div>\n\n",
    pieces: [
      "```", "```\n", "```js\n", "```py\n", "p", "y", "py", "thon", "js", "rust", "`", "#", "*",
      "<b>", "</b>", "<kbd>", "</kbd>", "<script>", "> ", "\n", "\n\n", "x", "<div>", "---\n",
    ],
    swaps: [("```\ndef f", "```python\ndef f")])

  private static let taggedTemplates = RandomEditInput(
    .javascript,
    unit: #"""
      const a = html`
        <div class="x">${v}<span>t</span></div>
      `;
      const s = css`
        a {
          color: red;
        }
        /* end */
      `;
      const b = html`
        <style>
          p {
            color: blue;
          }
          /* end */
        </style>
        <script>
          function run(arg) {
            return arg + 1;
          }
          /* end */
        </script>
        <div>
      `;
      const openStyle = html`<style>`;
      const mid = Foo;
      const closeStyle = html`q { color: green; }</style></div>`;

      """#,
    pieces: [
      "html`", "css`", "`", "${", "}", "<div>", "</div>", "\n", "{", ";", "x", "<style>",
      "</style>", "<script>", "</script>",
    ],
    swaps: [
      ("<span>t</span>", "<span><b></b>t</span>"),
      ("  a {\n", "  /* a {\n"),
      ("    p {\n", " /* p {\n"),
      ("    function run(arg) {\n", "    /* function run(arg) {\n"),
      ("const openStyle = html`<style>`;\n", ""),
      ("const openStyle = html`<style>`;", "const openStyle = raw`<style>`;"),
    ])

  private static let html = RandomEditInput(
    .html,
    unit: "<html>\n<script>\nconst a = html`<b>${x}</b>`;\n</script>\n<style>\na { color: red; }\n"
      + "</style>\n<p>text</p>\n",
    pieces: [
      "<script>", "</script>", "<style>", "</style>", "`", "html`", "\n", "{", "}", "<", ">", "x",
    ])

  private static let rustMacros = RandomEditInput(
    .rust,
    unit: #"""
      fn f() {
          let _ = "012345678901234567890123456789";
          short! { let z = 1; };
          quote! {
              let a = obj
                  .name
                  // call
                  ;
              let c = Item;
              inner! {
                  let d = obj
                      .deep
                      // inner
                      ;
              }
          };
          macro_rules! m {
              () => {
                  let e = obj
                      .prop
                      // rule
                      ;
              };
          }
      }

      """#,
    pieces: [
      "quote! {", "inner! {", "println!(", "vec![", ")", "]", "\"", "{", "}", ";", "\n", "//", "x",
      "!",
    ],
    swaps: [
      ("// call\n            ;", "// call\n          ();"),
      ("// inner\n                ;", "// inner\n                ();"),
      ("// rule\n                ;", "// rule\n                ();"),
      ("= Item;", "= xItem;"),
      ("    let _ = \"012345678901234567890123456789\";\n", ""),
      ("= Item;", "= item;"),
    ])

  func testMarkdownFollowsRandomEdits() throws {
    let seeds = Self.randomEditSeeds.prefix(1)
    try fuzz(Self.markdown, seeds: seeds, swapRounds: 1, steps: 0)
    try fuzz(Self.markdown, seeds: seeds, swapRounds: 0, steps: 5)
  }

  func testMarkdownFollowsRandomEditsAtFullScale() throws {
    try Fuzz.skipFullScaleIfExcluded()
    try fuzz(Self.markdown, seeds: Self.randomEditSeeds, swapRounds: 2, steps: 0)
    try fuzz(Self.markdown, seeds: Self.randomEditSeeds, swapRounds: 0, steps: 8)
  }

  func testTaggedTemplatesFollowRandomEdits() throws {
    try fuzz(Self.taggedTemplates, seeds: Self.randomEditSeeds.prefix(1), swapRounds: 1, steps: 2)
  }

  func testTaggedTemplatesFollowRandomEditsAtFullScale() throws {
    try Fuzz.skipFullScaleIfExcluded()
    try fuzz(Self.taggedTemplates, seeds: Self.randomEditSeeds, swapRounds: 2, steps: 3)
  }

  func testHTMLFollowsRandomEdits() throws {
    try fuzz(Self.html, seeds: Self.randomEditSeeds.prefix(1), swapRounds: 0, steps: 5)
  }

  func testHTMLFollowsRandomEditsAtFullScale() throws {
    try Fuzz.skipFullScaleIfExcluded()
    try fuzz(Self.html, seeds: Self.randomEditSeeds, swapRounds: 0, steps: 8)
  }

  func testRustMacrosFollowRandomEdits() throws {
    try fuzz(Self.rustMacros, seeds: Self.randomEditSeeds.prefix(1), swapRounds: 1, steps: 2)
  }

  func testRustMacrosFollowRandomEditsAtFullScale() throws {
    try Fuzz.skipFullScaleIfExcluded()
    try fuzz(Self.rustMacros, seeds: Self.randomEditSeeds, swapRounds: 2, steps: 3)
  }

  private func fuzz(
    _ input: RandomEditInput, seeds: some Sequence<UInt64>, swapRounds: Int = 0, steps: Int
  ) throws {
    let rules = try XCTUnwrap(registry.rules(for: input.language))
    let source = TextRope(
      String(repeating: input.unit, count: SyntaxLayers.block * 5 / 4 / input.unit.utf16.count + 1))
    var comparisons = 0
    var compared = 0
    for seed in seeds {
      let context = "\(input.language) seed \(seed)"
      var generator = SeededGenerator(seed: seed)
      let tracker = Tracker(source, rules: rules, registry: registry)
      tracker.settle()
      let swaps = (0..<swapRounds).flatMap { _ in input.swaps.shuffled(using: &generator) }
      var last = Tracker.Comparison.same
      let initial =
        swapRounds == 0
        || Fuzz.step(self, "\(context) の初期状態") {
          last = verify(tracker, rules: rules, allowsDivergence: false)
        }
      guard initial else { return }
      func play(_ edits: [TextEdit], allowsDivergence: Bool) -> [TextEdit] {
        let inverses = tracker.applyAndSettle(edits, using: &generator)
        last = verify(tracker, rules: rules, allowsDivergence: allowsDivergence)
        if swapRounds == 0 {
          comparisons += 1
          if last == .same { compared += 1 }
        }
        return inverses
      }
      var undo: [[TextEdit]] = []
      for step in 0..<(swaps.count + steps) {
        let passed = Fuzz.step(self, "\(context) の \(step) 手目") {
          if step < swaps.count {
            guard let edit = swapEdit(swaps[step], in: tracker.text, using: &generator) else {
              return
            }
            undo.append(play([edit], allowsDivergence: false))
          } else {
            let edits = randomEdits(of: tracker.text, pieces: input.pieces, using: &generator)
            undo.append(play(edits, allowsDivergence: true))
          }
        }
        guard passed else { return }
      }
      for (step, inverses) in undo.enumerated().reversed() {
        let passed = Fuzz.step(self, "\(context) の \(step) 手目の取り消し") {
          _ = play(inverses.reversed(), allowsDivergence: swapRounds == 0 || step > swaps.count)
        }
        guard passed else { return }
      }
      let returned = Fuzz.step(self, context) {
        XCTAssertEqual(tracker.text.contiguousUnits(), source.contiguousUnits(), "前提: 元の本文に戻った")
        XCTAssertEqual(last, .same, "seed \(seed): 元の本文に戻せば、新しく解いたものと揃う")
      }
      guard returned else { return }
    }
    if swapRounds == 0 {
      XCTAssertGreaterThanOrEqual(
        compared * 2, comparisons, "前提: 比べようとした手の半分以上で、誤りを含む木が食い違わずに比べられた")
    }
  }

  private func verify(
    _ tracker: Tracker, rules: GrammarRules, allowsDivergence: Bool
  ) -> Tracker.Comparison {
    let fresh = Tracker(tracker.text, rules: rules, registry: registry)
    fresh.settle()
    let comparison = tracker.compare(with: fresh)
    if !allowsDivergence {
      tracker.assertNoSyntaxErrors()
      fresh.assertNoSyntaxErrors()
      XCTAssertEqual(comparison, .same)
    } else if case .different(let difference) = comparison {
      XCTFail(difference)
    }
    return comparison
  }

  private func randomLocation(length: Int, using generator: inout SeededGenerator) -> Int {
    Int.random(in: 0..<3, using: &generator) == 0
      ? min(length, max(0, SyntaxLayers.block + Int.random(in: -200...200, using: &generator)))
      : Int.random(in: 0...length, using: &generator)
  }

  private func swapEdit(
    _ swap: RandomEditInput.Swap, in text: TextRope, using generator: inout SeededGenerator
  ) -> TextEdit? {
    let length = text.length
    let start = randomLocation(length: length, using: &generator)
    let full = text.substring(NSRange(location: 0, length: length)) as NSString
    var found = full.range(of: swap.from, options: .literal, range: NSRange(start..<length))
    if found.location == NSNotFound { found = full.range(of: swap.from, options: .literal) }
    guard found.location != NSNotFound else {
      XCTFail("本文に置換元がありません「\(swap.from)」")
      return nil
    }
    return TextEdit(range: found, replacement: swap.to).narrowed(replacing: text.units(in: found))
  }

  private func randomEdits(
    of text: TextRope, pieces: [String], using generator: inout SeededGenerator
  ) -> [TextEdit] {
    var edits: [TextEdit] = []
    var text = text
    for _ in 0..<Int.random(in: 1...3, using: &generator) {
      let edit = randomEdit(of: text, pieces: pieces, using: &generator)
      text.replace(edit.range, with: edit.replacement)
      edits.append(edit)
    }
    return edits
  }

  private func randomEdit(
    of text: TextRope, pieces: [String], using generator: inout SeededGenerator
  ) -> TextEdit {
    let length = text.length
    let location = randomLocation(length: length, using: &generator)
    let piece = pieces.randomElement(using: &generator)!
    switch Int.random(in: 0..<10, using: &generator) {
    case 0..<5:
      return TextEdit(range: NSRange(location: location, length: 0), replacement: piece)
    case 5..<7:
      let removed = min(length - location, Int.random(in: 1...8, using: &generator))
      return TextEdit(range: NSRange(location: location, length: removed), replacement: piece)
    case 7..<9:
      let removed = min(length - location, Int.random(in: 1...300, using: &generator))
      return TextEdit(range: NSRange(location: location, length: removed), replacement: "")
    default:
      let row = text.row(containing: min(location, max(0, length - 1)))
      let line = NSRange(
        location: text.lineStart(row), length: text.lineEnd(row) - text.lineStart(row))
      return Bool.random(using: &generator)
        ? TextEdit(range: line, replacement: "")
        : TextEdit(
          range: NSRange(location: line.location, length: 0), replacement: text.substring(line))
    }
  }
}

private struct RandomEditInput {
  typealias Swap = (from: String, to: String)

  let language: SyntaxLanguage
  let unit: String
  let pieces: [String]
  let swaps: [Swap]

  init(_ language: SyntaxLanguage, unit: String, pieces: [String], swaps: [Swap] = []) {
    self.language = language
    self.unit = unit
    self.pieces = pieces
    self.swaps = swaps
  }
}

private extension Tracker {
  func applyAndSettle(_ edits: [TextEdit], using generator: inout SeededGenerator) -> [TextEdit] {
    var inverses: [TextEdit] = []
    for edit in edits {
      inverses.append(apply(edit))
      let shown = Int.random(in: 0...text.length, using: &generator)
      settle(shown: shown..<min(text.length, shown + 3000))
    }
    settle()
    return inverses
  }
}
