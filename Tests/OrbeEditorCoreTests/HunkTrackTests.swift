import Foundation
import OrbeTestSupport
import XCTest

@testable import OrbeEditorCore

/// 編集でずらしたハンクと対（裏の結果が届く前）が、底と今の本文の正しい対応であること。壊れると並列の diff が precondition
/// で落ちる・ガターや diff の並びが本文の外や違う行を指す・行の中で改行した行が、結果が届くまで削除と追加の 2 行に分かれる。
@MainActor
final class HunkTrackTests: XCTestCase {
  private func opened(
    _ text: String, base: String, purpose: LineComparison.Purpose = .marks
  ) throws -> (EditorDocument, FakeTextSurface) {
    let dir = TestScratch.caseDir
      .appendingPathComponent("orbe-track-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("a.txt")
    try Data(text.utf8).write(to: url)
    let surface = FakeTextSurface(text: text)
    let document = EditorDocument(
      url: url, contents: try EditorDocument.read(url), surface: surface,
      registry: LanguageRegistry(queriesRoot: Queries.root))
    document.comparisonPurpose = purpose
    document.baseline = base
    XCTAssertTrue(document.waitUntilCaughtUp())
    return (document, surface)
  }

  private func lines(_ text: String) -> [Substring] {
    text.split(separator: "\n", omittingEmptySubsequences: false)
  }

  /// `LineDiff` の出力と同じ形か: 空の区間が無く・昇順・重ならない（間に文脈を挟む）・両側とも本文の中・区間の外の行は両側で 1 対 1 で
  /// 同じ中身（`contents` が false なら中身は見ない——行の数を変えない編集は、届くまで区間を変えない）。
  private func assertShape(
    _ hunks: [LineHunk], base: String, text: String, contents: Bool = true, _ context: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let (old, new) = (lines(base), lines(text))
    var (oldNext, newNext) = (0, 0)
    for (index, hunk) in hunks.enumerated() {
      let (o, n) = (hunk.oldLines, hunk.newLines)
      XCTAssertFalse(o.isEmpty && n.isEmpty, "空の区間は無い: \(context)", file: file, line: line)
      if index > 0 {
        XCTAssertGreaterThan(
          n.lowerBound, newNext, "区間の間に文脈を挟む: \(context)", file: file, line: line)
      } else {
        XCTAssertGreaterThanOrEqual(n.lowerBound, 0, "本文の先頭から: \(context)", file: file, line: line)
      }
      XCTAssertEqual(
        o.lowerBound - oldNext, n.lowerBound - newNext, "区間の外は 1 対 1: \(context)", file: file,
        line: line)
      XCTAssertLessThanOrEqual(
        o.upperBound, old.count, "古い側は本文の中: \(context)", file: file, line: line)
      XCTAssertLessThanOrEqual(
        n.upperBound, new.count, "新しい側は本文の中: \(context)", file: file, line: line)
      guard o.lowerBound >= oldNext, n.lowerBound >= newNext else { return }
      if contents {
        for k in 0..<min(o.lowerBound - oldNext, n.lowerBound - newNext) {
          XCTAssertEqual(
            old[oldNext + k], new[newNext + k], "文脈の行は同じ中身: \(context)", file: file, line: line)
        }
      }
      (oldNext, newNext) = (o.upperBound, n.upperBound)
    }
    XCTAssertEqual(
      old.count - oldNext, new.count - newNext, "末尾の文脈は 1 対 1: \(context)", file: file, line: line)
    guard contents, old.count - oldNext == new.count - newNext, oldNext <= old.count else { return }
    for k in 0..<(old.count - oldNext) {
      XCTAssertEqual(
        old[oldNext + k], new[newNext + k], "文脈の行は同じ中身: \(context)", file: file, line: line)
    }
  }

  /// 対が、両側とも昇順で、両端が同じ区間に入っているか。
  private func assertPairs(
    _ comparison: LineComparison, _ context: String, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    var previous = LinePair(old: -1, new: -1)
    for pair in comparison.pairs.entries.map(\.row) {
      XCTAssertTrue(
        pair.old > previous.old && pair.new > previous.new, "昇順: \(context)", file: file, line: line
      )
      XCTAssertTrue(
        comparison.hunks.contains {
          $0.oldLines.contains(pair.old) && $0.newLines.contains(pair.new)
        }, "両端は同じ区間に入る: \(context)", file: file, line: line)
      previous = pair
    }
  }

  /// 変わっていない行を途中で割る・つなぐと、中身の残る行は、範囲を持たない対として区間に入る。中身の残らない行は対に
  /// ならない。離れた区間と、その対には触れない。
  func testARowEnteringAHunkStaysPairedWithTheRowThatKeepsItsText() throws {
    let base = "zero\nlet a = 1\nabcdef\nghij\nlet z = 1\n"
    let text = "zero\nlet a = 2\nabcdef\nghij\nlet z = 2\n"
    let changed = [LinePair(old: 1, new: 1), LinePair(old: 4, new: 4)]
    for (name, find, replacement, hunks, pairs) in [
      (
        "途中の改行", "ef", "e\nf",
        [LineHunk(old: 1..<3, new: 1..<4), LineHunk(old: 4..<5, new: 5..<6)],
        [changed[0], LinePair(old: 2, new: 2), LinePair(old: 4, new: 5)]
      ),
      (
        "行のつなぎ", "f\ng", "fg", [LineHunk(old: 1..<5, new: 1..<4)],
        [changed[0], LinePair(old: 2, new: 2), LinePair(old: 4, new: 3)]
      ),
      (
        "行ごとの削除", "abcdef\n", "",
        [LineHunk(old: 1..<3, new: 1..<2), LineHunk(old: 4..<5, new: 3..<4)],
        [changed[0], LinePair(old: 4, new: 3)]
      ),
      (
        "行末の改行", "ef\n", "ef\n\n",
        [
          LineHunk(old: 1..<2, new: 1..<2), LineHunk(old: 3..<3, new: 3..<4),
          LineHunk(old: 4..<5, new: 5..<6),
        ], [changed[0], LinePair(old: 4, new: 5)]
      ),
    ] {
      let (document, surface) = try opened(text, base: base, purpose: .diff)
      XCTAssertEqual(document.comparison.pairs.entries.map(\.row), changed, "前提: \(name)")
      let range = (surface.text as NSString).range(of: find)
      surface.replace(range, with: replacement)
      XCTAssertEqual(document.hunks, hunks, name)
      XCTAssertEqual(document.comparison.pairs.entries.map(\.row), pairs, name)
      assertPairs(document.comparison, name)
      for pair in pairs where !changed.contains(where: { $0.old == pair.old }) {
        XCTAssertTrue(document.comparison.pairs.spans(of: pair.new).isEmpty, "範囲は持たない: \(name)")
      }
    }
  }

  /// 空行の先頭から次の行の終わりまでを消しても、どの対も両端が同じ区間に入り、消した行だけが対の無い行になる。
  func testDeletingABlankLineTogetherWithAPairedLineKeepsBothEndsOfEveryPairInOneHunk() throws {
    let (document, surface) = try opened(
      "a\n\nlet limit = 256\nz", base: "a\n\nfoo()\nlet limit = 64\nz", purpose: .diff)
    XCTAssertEqual(
      document.comparison.pairs.entries.map(\.row), [LinePair(old: 3, new: 2)], "前提: 対がある")
    surface.replace((surface.text as NSString).range(of: "\nlet limit = 256"), with: "")
    XCTAssertFalse(document.hunksAreCurrent, "前提: 裏の結果が届く前")
    assertPairs(document.comparison, "空行と次の行の削除")
    XCTAssertEqual(
      LineCorrespondence(document.comparison).remainders, [LineHunk(old: 2..<4, new: 2..<2)])
  }

  /// 行数を変えながら 2 つの区間をまたぐ外の書き換え（差し替えは 1 つの縮めた編集になる）。
  func testAReplacementSpanningTwoHunksKeepsTheShape() throws {
    let base = "a\nb\nc\nd\ne\nf\ng\nh\n"
    let (document, surface) = try opened("a\nb\nC\nd\nE\nf\ng\nh\n", base: base)
    XCTAssertEqual(document.hunks.count, 2)
    let next = "a\nX\nC\nd\nE\nf\nY\nY2\nh\n"
    surface.replaceAll(with: next)
    assertShape(document.hunks, base: base, text: next, "2 区間をまたぐ")
    XCTAssertEqual(document.hunks, [LineHunk(oldStart: 2, oldCount: 6, newStart: 2, newCount: 7)])
  }

  /// 最後の行の途中から末尾まで消す外の書き換え。
  func testCuttingTheLastLinesFromTheMiddleOfALineKeepsTheShape() throws {
    let base = "a\nb\nX\nY"
    let (document, surface) = try opened("a\nb\nc", base: base)
    surface.replaceAll(with: "a\nb")
    assertShape(document.hunks, base: base, text: "a\nb", "行の途中から末尾まで")

    let longBase = (0..<10).map(String.init).joined(separator: "\n")
    let (other, otherSurface) = try opened(
      (0..<9).map(String.init).joined(separator: "\n"), base: longBase)
    otherSurface.replaceAll(with: "0\n1\n2\n3\n4\n5")
    assertShape(other.hunks, base: longBase, text: "0\n1\n2\n3\n4\n5", "末尾を縮める")
  }

  /// 行末の Enter・行ごとの挿入と削除は、変えていない行を区間に入れない（届く結果と同じ印）。行の中の Enter は、割った
  /// 行を変更に入れる。
  func testLineBreaksAtTheEndOfALineAddOnlyTheNewRow() throws {
    let base = "a\nbc\n"
    let (document, surface) = try opened(base, base: base)
    surface.replace(NSRange(location: 1, length: 0), with: "\n")
    XCTAssertEqual(
      document.hunks, [LineHunk(oldStart: 1, oldCount: 0, newStart: 2, newCount: 1)],
      "行末の Enter は追加 1 行")
    XCTAssertTrue(document.waitUntilCaughtUp())
    let arrived = document.hunks
    surface.replace(NSRange(location: 1, length: 1), with: "")
    XCTAssertEqual(document.hunks, [], "足した改行を消せば、区間は無くなる")
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertEqual(
      arrived, [LineHunk(oldStart: 1, oldCount: 0, newStart: 2, newCount: 1)], "届く結果と同じ")

    surface.replace(NSRange(location: 2, length: 0), with: "x\ny\n")
    XCTAssertEqual(
      document.hunks, [LineHunk(oldStart: 1, oldCount: 0, newStart: 2, newCount: 2)],
      "行頭から行頭は行ごとの追加")
    XCTAssertTrue(document.waitUntilCaughtUp())
    surface.replace(NSRange(location: 2, length: 4), with: "")
    XCTAssertEqual(document.hunks, [], "行ごとの削除")
    XCTAssertTrue(document.waitUntilCaughtUp())

    surface.replace(NSRange(location: 3, length: 0), with: "\n")
    XCTAssertEqual(
      document.hunks, [LineHunk(oldStart: 2, oldCount: 1, newStart: 2, newCount: 2)],
      "bc の中の Enter は bc の変更")
    assertShape(document.hunks, base: base, text: surface.text, "行の中の Enter")
  }

  /// 編集より前にあって接しない区間は、間の文脈が 1 行でもそのまま残る——届いた結果を今の版へ写すときの、前の編集より
  /// 後ろへ続く編集でも（飲み込むと、離れた所に変更がある状態の Enter で、間の文脈がまとめて 1 つの変更に出る）。
  func testHunksBeforeAnEditStayAsTheyAre() throws {
    let (document, surface) = try opened("A\nb\nc\nd\ne\n", base: "a\nb\nc\nd\ne\n")
    let arrived = document.hunks
    var since: [VersionedEdit] = []
    document.onTextChange = { since += $0 }
    let modified = LineHunk(oldStart: 1, oldCount: 1, newStart: 1, newCount: 1)
    let afterB = LineHunk(oldStart: 2, oldCount: 0, newStart: 3, newCount: 1)
    surface.replace(NSRange(location: 3, length: 0), with: "\n")
    XCTAssertEqual(document.hunks, [modified, afterB], "b の行末の Enter")
    surface.replace(NSRange(location: 6, length: 0), with: "\n")
    let expected = [modified, afterB, LineHunk(oldStart: 3, oldCount: 0, newStart: 5, newCount: 1)]
    XCTAssertEqual(document.hunks, expected, "続けて c の行末の Enter")
    XCTAssertEqual(
      VersionedEdit.track(arrived, through: since).hunks, expected, "届いた版から 2 つの Enter をまとめて写す")
  }

  /// CRLF の文書でも、行末（`\r` の前）の Enter と行末から行末までの削除は、始まりの行を区間に入れない（届く結果と同じ印）。
  func testCRLFLineEndEditsKeepTheStartRow() throws {
    let base = "a\r\nbc\r\n"
    let (document, surface) = try opened(base, base: base)
    for replacement in ["\r\n", "\r\n  "] {
      surface.replace(NSRange(location: 1, length: 0), with: replacement)
      let tracked = document.hunks
      XCTAssertEqual(
        tracked, [LineHunk(oldStart: 1, oldCount: 0, newStart: 2, newCount: 1)],
        "行末の Enter は追加 1 行: \(replacement.debugDescription)")
      XCTAssertTrue(document.waitUntilCaughtUp())
      XCTAssertEqual(document.hunks, tracked, "届く結果と同じ")
      surface.replace(NSRange(location: 1, length: replacement.utf16.count), with: "")
      XCTAssertTrue(document.waitUntilCaughtUp())
    }

    let joined = "a\r\nbc\r\nd\r\n"
    let (other, otherSurface) = try opened(joined, base: joined)
    otherSurface.replace(NSRange(location: 1, length: 4), with: "")
    let tracked = other.hunks
    XCTAssertEqual(
      tracked, [LineHunk(oldStart: 2, oldCount: 1, newStart: 1, newCount: 0)], "行ごとの削除")
    XCTAssertTrue(other.waitUntilCaughtUp())
    XCTAssertEqual(other.hunks, tracked, "届く結果と同じ")
  }

  /// 複数のカーソルで、連続する行を同時に消す・戻すときも、変えていない始まりの行を区間に入れない（届く結果と同じ印）。
  func testABatchOnConsecutiveRowsKeepsTheStartRow() throws {
    let cases = [
      (
        name: "空行 2 つの Backspace", text: "abc\n\n\nxyz\n", at: [3, 4], length: 1, to: "",
        hunk: LineHunk(oldStart: 2, oldCount: 2, newStart: 1, newCount: 0)
      ),
      (
        name: "1 字だけの行の、行頭と行末での Backspace", text: "abc\nd\nxyz\n", at: [3, 4], length: 1, to: "",
        hunk: LineHunk(oldStart: 2, oldCount: 1, newStart: 1, newCount: 0)
      ),
      (
        name: "空行 2 つの Backspace の取り消し", text: "abc\nxyz\n", at: [3, 3], length: 0, to: "\n",
        hunk: LineHunk(oldStart: 1, oldCount: 0, newStart: 2, newCount: 2)
      ),
      (
        name: "行末から次の行末までの選択 2 つの削除", text: "abc\nde\nfg\nxyz\n", at: [3, 6], length: 3, to: "",
        hunk: LineHunk(oldStart: 2, oldCount: 2, newStart: 1, newCount: 0)
      ),
    ]
    for item in cases {
      let (document, surface) = try opened(item.text, base: item.text)
      surface.apply(
        item.at.map {
          TextEdit(range: NSRange(location: $0, length: item.length), replacement: item.to)
        })
      XCTAssertEqual(document.hunks, [item.hunk], item.name)
      XCTAssertTrue(document.waitUntilCaughtUp())
      XCTAssertEqual(document.hunks, [item.hunk], "届く結果と同じ: \(item.name)")
    }
  }

  /// 行をつなぐ削除は、始まりの行と終わりの行の残りが違えば、始まりの行を変更に入れる（つないだ行は中身が変わる）。
  func testADeletionJoiningRowsWithDifferentRestsChangesTheStartRow() throws {
    let base = "ab\ncd\n"
    let (document, surface) = try opened(base, base: base)
    surface.replace(NSRange(location: 1, length: 3), with: "")
    let tracked = document.hunks
    XCTAssertEqual(
      tracked, [LineHunk(oldStart: 1, oldCount: 2, newStart: 1, newCount: 1)], "ab と cd が ad になる")
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertEqual(document.hunks, tracked, "届く結果と同じ")
  }

  /// 乱数の編集の束（複数の区間を変える操作を含み、届く前に重ねる）で、ずらしたハンクと対がいつでも正しい対応の形を保つ。
  /// 届いた結果を今の版へ写す道——届いた版の後の束をまたぐ編集の列をまとめてずらす——も同じ形になる。中身の対応は、届いて
  /// から行の数を変えない編集が無い間だけ見る。
  func testRandomEditsKeepTheHunksAValidCorrespondence() throws {
    var random = SeededGenerator(seed: 0x5eed)
    let pieces = ["a", "b", "\n", "\n", "ab\n", "\nb", ""]
    func text(_ count: Int) -> String {
      (0..<count).map { _ in pieces[Int.random(in: pieces.indices, using: &random)] }.joined()
    }
    let breaks = { (string: String) in string.filter { $0 == "\n" }.count }
    for round in 0..<200 {
      let base = text(Int.random(in: 0..<12, using: &random))
      let (document, surface) = try opened(
        text(Int.random(in: 0..<12, using: &random)), base: base, purpose: .diff)
      let arrived = document.comparison
      var since: [VersionedEdit] = []
      document.onTextChange = { since += $0 }
      var exact = true
      for step in 0..<8 {
        var edits: [TextEdit] = []
        var next = 0
        for _ in 0..<Int.random(in: 1...3, using: &random) where next <= surface.length {
          let location = Int.random(in: next...surface.length, using: &random)
          let range = NSRange(
            location: location,
            length: Int.random(in: 0...(surface.length - location), using: &random))
          let replacement = text(Int.random(in: 0..<3, using: &random))
          if breaks(surface.substring(in: range)) == breaks(replacement) { exact = false }
          edits.append(TextEdit(range: range, replacement: replacement))
          next = NSMaxRange(range) + 1
        }
        surface.apply(edits)
        assertShape(
          document.hunks, base: base, text: surface.text, contents: exact, "回 \(round) の \(step)")
        assertPairs(document.comparison, "回 \(round) の \(step)")
      }
      let carried = arrived.tracked(through: since)
      assertShape(
        carried.hunks, base: base, text: surface.text, contents: exact,
        "回 \(round) の届いた版から写す")
      assertPairs(carried, "回 \(round) の届いた版から写す")
      XCTAssertTrue(document.waitUntilCaughtUp())
      assertShape(document.hunks, base: base, text: surface.text, "回 \(round) の届いた結果")
    }
  }
}
