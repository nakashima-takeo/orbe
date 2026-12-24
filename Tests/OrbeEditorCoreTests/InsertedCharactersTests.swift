import Foundation
import OrbeTestSupport
import XCTest

@testable import OrbeEditorCore

/// 行の中へ差し込む字の、編集でのずらし・違う行の比較・行の中身への収め方。壊れると、打鍵の後に消えた字が別の字の横に描かれる・
/// 裏の結果が届いても折り返しが前の段のまま残る・変わっていない行まで折り返し直して、大きな差分で打鍵が遅れる。
@MainActor
final class InsertedCharactersTests: XCTestCase {
  private typealias Span = InsertedCharacters.Span
  private typealias Row = InsertedCharacters.Row

  private func inserted(_ rows: [(line: Int, spans: [Span])]) -> InsertedCharacters {
    var inserted = InsertedCharacters()
    for row in rows {
      inserted.document.append(Row(line: row.line, source: 0, sourceLine: row.line), row.spans)
    }
    return inserted
  }

  private func span(_ columns: Range<Int>, _ text: Range<Int>) -> Span {
    Span(columns: columns, text: text, style: 0)
  }

  /// 編集 1 つでのずらし。付き先に掛からない差し込みはそのまま動き、掛かる編集は付き先を広げ、隣り合う差し込みは字の範囲ごと
  /// 1 つにまとまる。差し込みの動かない編集は、変わらないと知らせる。
  func testEditsMoveAndMergeInsertions() {
    // 「abcdefgh」の列 2..<4 と 6..<6 に付く。
    let spans = [span(2..<4, 1..<3), span(6..<6, 5..<8)]
    struct Case {
      let name: String
      /// 置き換える範囲と、置き換えた後の字。
      let edit: (Range<Int>, String)
      let expected: [Span]
      var line = 0
      var changes = true
    }
    let cases = [
      Case(
        name: "前で打つ", edit: (0..<0, "xy"), expected: [span(4..<6, 1..<3), span(8..<8, 5..<8)]),
      Case(name: "後ろで打つ", edit: (7..<7, "x"), expected: spans, changes: false),
      Case(
        name: "間で打つ", edit: (5..<5, "x"), expected: [span(2..<4, 1..<3), span(7..<7, 5..<8)]),
      Case(name: "付き先の中を置き換える", edit: (3..<4, "x"), expected: spans, changes: false),
      Case(
        name: "付き先の中で打つ", edit: (3..<3, "x"),
        expected: [span(2..<5, 1..<3), span(7..<7, 5..<8)]),
      Case(
        name: "空の付き先で打つ", edit: (6..<6, "x"),
        expected: [span(2..<4, 1..<3), span(6..<7, 5..<8)]),
      Case(name: "2 つに掛かる削除", edit: (3..<7, ""), expected: [span(2..<3, 1..<8)]),
      Case(name: "前で改行", edit: (0..<0, "\n"), expected: spans, line: 1),
    ]
    let text = TextRope("abcdefgh\nnext\n")
    let edit = { (range: Range<Int>, replacement: String) in
      TextEdit(
        range: NSRange(location: range.lowerBound, length: range.count),
        replacement: ContiguousArray(replacement.utf16))
    }
    for sample in cases {
      var inserted = inserted([(0, spans)])
      XCTAssertEqual(
        inserted.track(through: [edit(sample.edit.0, sample.edit.1)], in: text), sample.changes,
        sample.name)
      var expected = InsertedCharacters()
      expected.document.append(Row(line: sample.line, source: 0, sourceLine: 0), sample.expected)
      XCTAssertEqual(inserted, expected, sample.name)
    }
    var removed = inserted([(0, spans)])
    XCTAssertTrue(removed.track(through: [edit(0..<9, "")], in: text))
    XCTAssertTrue(removed.isEmpty, "行の全部を消す")
  }

  /// 乱数の編集でずらした差し込みは、文書が同じ編集でずらした対から作り直したものと、字の範囲を持つ行で一致し、変わったのに
  /// 変わらないと知らせることはない。
  func testRandomEditsMoveInsertionsLikeTheDocumentsPairs() throws {
    var random = SeededGenerator(seed: 0x7e31)
    var moved = 0
    for round in 0..<200 {
      let base = Self.text(Int.random(in: 4..<30, using: &random), &random)
      let (document, surface) = try opened(Self.tweaked(base, &random), base: base)
      var inserted = inserted(of: document)
      for step in 0..<6 {
        let edits = Self.edits(document.text, &random)
        let before = inserted
        let changed = inserted.track(through: edits, in: document.text)
        surface.apply(edits)
        XCTAssertEqual(
          inserted.document.drawn, self.inserted(of: document).document.drawn,
          "回 \(round) の \(step): \(edits)")
        XCTAssertTrue(changed || inserted == before, "回 \(round) の \(step): \(edits)")
        if changed { moved += 1 }
      }
    }
    XCTAssertGreaterThan(moved, 200, "前提: 差し込みの動く編集が続く")
  }

  /// 違う行は、増えた・減った・中身の違う行だけで、替わった出どころから字を取る行は中身が同じでも含む。
  func testChangesNameOnlyTheLinesThatDiffer() {
    let kept = [span(0..<1, 0..<2)]
    var old = inserted([(1, kept), (3, kept), (5, kept), (8, kept)])
    var new = inserted([(1, kept), (4, kept), (5, [span(0..<1, 0..<3)]), (8, kept)])
    old.document.append(Row(line: 9, source: 1, sourceLine: 0), kept)
    new.document.append(Row(line: 9, source: 1, sourceLine: 0), kept)
    old.sources = [old.document]
    XCTAssertEqual(new.changes(from: new), .init(document: [], sources: []))
    XCTAssertEqual(
      new.changes(from: old), .init(document: [3, 4, 5], sources: [[1, 3, 5, 8, 9]]))
    XCTAssertEqual(new.changes(from: new, renewed: [1]).document, [9])
    XCTAssertEqual(old.changes(from: old, renewed: [0]).sources, [[1, 3, 5, 8, 9]])
  }

  /// 収めるのは、その行の付き先と字の範囲だけ。収まっている行は、変わらないと知らせる。
  func testFittingClampsOnlyTheLineItIsAskedFor() {
    let spans = [span(1..<2, 0..<3), span(4..<9, 5..<9)]
    var inserted = inserted([(0, spans), (1, spans)])
    XCTAssertFalse(inserted.fit(0, of: nil, length: 9, sourceLength: 9))
    XCTAssertFalse(inserted.fit(2, of: nil, length: 0, sourceLength: 0))
    XCTAssertTrue(inserted.fit(1, of: nil, length: 3, sourceLength: 7))
    XCTAssertEqual(
      inserted, self.inserted([(0, spans), (1, [span(1..<2, 0..<3), span(3..<3, 5..<7)])]))
  }

  private func opened(_ text: String, base: String) throws -> (EditorDocument, FakeTextSurface) {
    let url = TestScratch.caseDir.appendingPathComponent("orbe-inserted-\(UUID().uuidString).txt")
    try Data(text.utf8).write(to: url)
    let surface = FakeTextSurface(text: text)
    let document = EditorDocument(
      url: url, contents: try EditorDocument.read(url), surface: surface,
      registry: LanguageRegistry(queriesRoot: Queries.root))
    document.comparisonPurpose = .diff
    document.baseline = base
    XCTAssertTrue(document.waitUntilCaughtUp())
    return (document, surface)
  }

  /// 文書の対の、書き換え前の行の消えた字を、後の行へ差し込んだもの。
  private func inserted(of document: EditorDocument) -> InsertedCharacters {
    var inserted = InsertedCharacters()
    let pairs = document.comparison.pairs
    for entry in pairs.entries {
      inserted.document.append(
        Row(line: entry.row.new, source: 0, sourceLine: entry.row.old),
        pairs.spans[entry.spans].map { Span(columns: $0.new, text: $0.old, style: 0) })
    }
    return inserted
  }

  private static func text(_ count: Int, _ random: inout SeededGenerator) -> String {
    let pieces = ["let ", "maxLen", "日本", "かな", "👍", "12", " ", "(", "\n", "\n", "\n    ", "\r\n"]
    return (0..<count).map { _ in pieces[Int.random(in: pieces.indices, using: &random)] }.joined()
  }

  /// 3 か所を別の字に替えた本文。
  private static func tweaked(_ text: String, _ random: inout SeededGenerator) -> String {
    var characters = Array(text)
    for _ in 0..<3 {
      let start = Int.random(in: 0...characters.count, using: &random)
      let end = min(characters.count, start + Int.random(in: 0...3, using: &random))
      characters.replaceSubrange(
        start..<end, with: self.text(Int.random(in: 0...1, using: &random), &random))
    }
    return String(characters)
  }

  private static func edits(_ text: TextRope, _ random: inout SeededGenerator) -> [TextEdit] {
    var edits: [TextEdit] = []
    var next = 0
    for _ in 0..<Int.random(in: 1...3, using: &random) where next <= text.length {
      let start = Int.random(in: next...text.length, using: &random)
      let length = Int.random(in: 0...min(12, text.length - start), using: &random)
      edits.append(
        TextEdit(
          range: NSRange(location: start, length: length),
          replacement: ContiguousArray(
            self.text(Int.random(in: 0...2, using: &random), &random).utf16)))
      next = start + length + 1
    }
    return edits
  }
}
