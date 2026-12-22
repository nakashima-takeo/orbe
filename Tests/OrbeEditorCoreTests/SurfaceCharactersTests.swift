import Foundation
import OrbeTestSupport
import XCTest

@testable import OrbeEditorCore

/// 裏の結果が届くまで、変わった字の範囲が編集に付いて動くことと、面が自分の編集でずらした範囲が、文書が同じ編集でずらした
/// 対から作る範囲と一致すること。壊れると、打つたびに濃い地が字からずれる・日本語の変換の途中で濃い地が未確定文字列の全体へ
/// 広がり、裏の結果が届くと戻る（ちらつく）・範囲の順が崩れて面が契約の違反で止まる（アプリが落ちる）。
@MainActor
final class SurfaceCharactersTests: XCTestCase {
  /// 濃い地の付いた字の中とすぐ隣で打った字には地が付き、手前を書き換えれば地が字と一緒に動き、行頭の改行では下の行へ、上の行の削除では
  /// 上の行へ、中身と一緒に移り、行を消せばその行の地も消える。地は、置き換えの前後で変わらない先頭と末尾の字には広がらない。
  func testTheMarksFollowTheCharactersUntilTheResultArrives() throws {
    let base = "let a = 1\nlet b = 2\nlet limit = 64"
    let text = "let a = 1\nlet b = 2\nlet limit = 256"
    let (a, b) = ("let a = 1", "let b = 2")
    let cases = [
      (name: "すぐ後ろ", from: "= 256", to: "= 2560", marked: [a, b, "let limit = «2560»"]),
      (name: "すぐ前", from: "256", to: "1256", marked: [a, b, "let limit = «1256»"]),
      (name: "中", from: "256", to: "2956", marked: [a, b, "let limit = «2956»"]),
      (name: "手前", from: " limit", to: " max", marked: [a, b, "let max = «256»"]),
      (name: "行頭の改行", from: "let l", to: "\nlet l", marked: [a, b, "", "let limit = «256»"]),
      (name: "離れた上の行の削除", from: "let a = 1\n", to: "", marked: [b, "let limit = «256»"]),
      (name: "行の削除", from: "\nlet limit = 256", to: "", marked: [a, b]),
    ]
    for item in cases {
      let (document, surface) = try opened(
        ContiguousArray(text.utf16), base: ContiguousArray(base.utf16))
      surface.replace((text as NSString).range(of: item.from), with: item.to)
      XCTAssertFalse(document.hunksAreCurrent, "前提: 裏の結果が届く前: \(item.name)")
      XCTAssertEqual(
        document.comparison.pairs.marked(.new, in: surface.text), item.marked, item.name)
    }
  }

  /// 乱数の編集の束（複数の区間・元の字の一部だけを変える置き換え・本文の丸ごとの差し替え）を、裏の結果が届く前に重ねても
  /// 一致し続け、対と範囲は面に置ける形を保つ。
  func testRandomBatchesMoveTheRangesLikeTheDocumentsPairs() throws {
    var random = SeededGenerator(seed: 0xc4a2)
    var moved = 0
    for round in 0..<200 {
      let base = Self.units(Int.random(in: 4..<30, using: &random), &random)
      let text = (0..<3).reduce(base) { text, _ in Self.tweaked(text, &random) }
      let (document, surface) = try opened(text, base: base)
      var characters = ranges(of: document)
      for step in 0..<6 {
        let edits = Self.batch(document.text, &random)
        let before = characters
        characters.track(through: edits, in: document.text)
        surface.apply(edits)
        let context = "回 \(round) の \(step): \(edits)"
        XCTAssertEqual(characters, ranges(of: document), context)
        assertPlaceable(
          document.comparison, old: String(decoding: base, as: UTF16.self), new: surface.text,
          context)
        if characters != before { moved += 1 }
      }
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

  /// 途中の数字ぶんを別の字に替えた列。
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

  /// `text` への編集の束。4 回に 1 回は本文の丸ごとの差し替え。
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
