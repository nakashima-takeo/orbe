import Foundation
import OrbeTestSupport
import XCTest

@testable import OrbeEditorCore

@MainActor
final class SurfaceCharactersTests: XCTestCase {
  private struct Case {
    let name: String
    var base = "a\n\n    let limit = 64"
    var text = "a\n\n    let limit = 256"
    let from: String
    let to: String
    let marked: [String]
  }

  private static let cases = [
    Case(name: "すぐ後ろ", from: "= 256", to: "= 2560", marked: ["a", "", "    let limit = «2560»"]),
    Case(name: "すぐ前", from: "256", to: "1256", marked: ["a", "", "    let limit = «1256»"]),
    Case(name: "中", from: "256", to: "2956", marked: ["a", "", "    let limit = «2956»"]),
    Case(name: "手前", from: " limit", to: " max", marked: ["a", "", "    let max = «256»"]),
    Case(name: "離れた上の行の削除", from: "a\n", to: "", marked: ["", "    let limit = «256»"]),
    Case(name: "行の削除", from: "\n    let limit = 256", to: "", marked: ["a", ""]),
    Case(
      name: "行の中身をすべて何行かに書き換えたら、どの行にも付かない", from: "let limit = 256",
      to: "guard ready\nreturn", marked: ["a", "", "    guard ready", "return"]),
    Case(
      name: "割れて字下げだけが残る行には付かない", base: "            x = 1", text: "            x = 2",
      from: " x", to: " \n  x", marked: ["            ", "  x = «2»"]),
    Case(
      name: "割れた前の字が多ければ、前の行", from: "256", to: "2\n56",
      marked: ["a", "", "    let limit = «2»", "56"]),
    Case(
      name: "割れた後ろの字が多ければ、後ろの行", base: "f(alphabet)", text: "f(one, two, alphabet)",
      from: "one, two", to: "one,\ntwo", marked: ["f(one,", "«two, »alphabet)"]),
    Case(
      name: "割れた字が同じ数なら、前の行", from: "limit", to: "lim\nit",
      marked: ["a", "", "    let lim", "it = 256"]),
    Case(
      name: "つながる後ろの字が多ければ、後ろの行の地", from: "a\n\n    let", to: "a let",
      marked: ["a let limit = «256»"]),
    Case(
      name: "つながる前の字が多ければ、前の行の地", base: "let alphabet = beta\nf(64)",
      text: "let alphabet = gamma\nf(256)", from: "gamma\nf", to: "gammaf",
      marked: ["let alphabet = «gamma»f(256)"]),
  ]

  func testTheMarksFollowTheCharactersUntilTheResultArrives() throws {
    for item in Self.cases {
      let (document, surface) = try opened(
        ContiguousArray(item.text.utf16), base: ContiguousArray(item.base.utf16))
      surface.replace((item.text as NSString).range(of: item.from), with: item.to)
      XCTAssertFalse(document.hunksAreCurrent, "前提: 裏の結果が届く前: \(item.name)")
      XCTAssertEqual(
        document.comparison.pairs.marked(.new, in: surface.text), item.marked, item.name)
      assertPlaceable(document.comparison, old: item.base, new: surface.text, item.name)
    }
  }

  func testRandomBatchesMoveTheRangesLikeTheDocumentsPairs() throws {
    var random = SeededGenerator(seed: 0xc4a2)
    var moved = 0
    for round in 0..<200 {
      let base = Self.units(Int.random(in: 4..<30, using: &random), &random)
      let text = (0..<3).reduce(base) { text, _ in Self.tweaked(text, &random) }
      let (document, surface) = try opened(text, base: base)
      var characters = ranges(of: document)
      let arrived = document.comparison
      var since: [VersionedEdit] = []
      document.onTextChange = { since += $0 }
      for step in 0..<6 {
        let edits = Self.batch(document.text, &random)
        let before = characters
        characters.track(through: edits, in: document.text)
        surface.apply(edits)
        let context = "回 \(round) の \(step): \(edits)"
        XCTAssertEqual(
          characters.document.drawn, ranges(of: document).document.drawn, context)
        assertPlaceable(
          document.comparison, old: String(decoding: base, as: UTF16.self), new: surface.text,
          context)
        if characters != before { moved += 1 }
      }
      XCTAssertEqual(
        arrived.tracked(through: since).pairs, document.comparison.pairs, "回 \(round) をまとめてずらす")
    }
    XCTAssertGreaterThan(moved, 200, "前提: 範囲の動く編集が数多く起きる")
  }

  private func opened(
    _ text: ContiguousArray<UInt16>, base: ContiguousArray<UInt16>
  ) throws -> (EditorDocument, FakeTextSurface) {
    let text = String(decoding: text, as: UTF16.self)
    let url = TestScratch.caseDir.appendingPathComponent("orbe-characters-\(UUID().uuidString).txt")
    try Data(text.utf8).write(to: url)
    let surface = FakeTextSurface(text: text)
    let document = EditorDocument(
      url: url, contents: try EditorDocument.read(url), surface: surface,
      registry: LanguageRegistry(queriesRoot: Queries.root))
    document.comparisonPurpose = .diff
    document.baseline = String(decoding: base, as: UTF16.self)
    XCTAssertTrue(document.waitUntilCaughtUp())
    return (document, surface)
  }

  private func ranges(of document: EditorDocument) -> SurfaceCharacters {
    var characters = SurfaceCharacters()
    characters.document.append(document.comparison.pairs, .new, style: 0)
    return characters
  }

  private static let pieces = [
    "let ", "maxLen", "日本", "かな", "👍", "👎", "12", " ", "(", "\n", "\n", "\n    ", "\r\n",
  ].map { ContiguousArray($0.utf16) }

  private static func units(
    _ count: Int, _ random: inout SeededGenerator
  ) -> ContiguousArray<UInt16> {
    ContiguousArray(
      (0..<count).flatMap { _ in pieces[Int.random(in: pieces.indices, using: &random)] })
  }

  private static func tweaked(
    _ units: ContiguousArray<UInt16>, _ random: inout SeededGenerator
  ) -> ContiguousArray<UInt16> {
    let start = Int.random(in: 0...units.count, using: &random)
    let end = min(units.count, start + Int.random(in: 0...3, using: &random))
    var result = units
    result.replaceSubrange(
      start..<end, with: self.units(Int.random(in: 0...1, using: &random), &random))
    return result
  }

  private static func batch(_ text: TextRope, _ random: inout SeededGenerator) -> [TextEdit] {
    let edit = { (range: NSRange, random: inout SeededGenerator) in
      TextEdit(
        range: range,
        replacement: Bool.random(using: &random)
          ? tweaked(text.units(in: range), &random)
          : units(Int.random(in: 0...2, using: &random), &random))
    }
    if Int.random(in: 0..<4, using: &random) == 0 {
      let whole = NSRange(location: 0, length: text.length)
      return [TextEdit(range: whole, replacement: tweaked(text.units(in: whole), &random))]
    }
    var edits: [TextEdit] = []
    var next = 0
    for _ in 0..<Int.random(in: 1...3, using: &random) where next <= text.length {
      let start = Int.random(in: next...text.length, using: &random)
      let end = min(text.length, start + Int.random(in: 0...12, using: &random))
      edits.append(edit(NSRange(location: start, length: end - start), &random))
      next = end + 1
    }
    return edits
  }
}

extension RowRanges {
  var drawn: RowRanges {
    var drawn = RowRanges()
    for entry in entries where !entry.spans.isEmpty { drawn.append(entry.row, spans[entry.spans]) }
    return drawn
  }
}
