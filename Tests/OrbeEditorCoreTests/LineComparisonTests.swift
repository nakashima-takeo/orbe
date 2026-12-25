import OrbeTestSupport
import XCTest

@testable import OrbeEditorCore

/// 書き換えた行の、変わった字の範囲（diff が濃い地を付ける字）。壊れると、変わった字に地が付かない・変わっていない字に付く・
/// 地が細かく途切れて変更が読み取れない・範囲の順が崩れて面が契約の違反で止まる（アプリが落ちる）。
final class LineComparisonTests: XCTestCase {
  /// 書き換えの例。`«` と `»` で囲んだ字に地が付き、囲みを除いた行が比べる本文になる。
  struct Case {
    let name: String
    let old: [String]
    let new: [String]
  }

  private static let cases = [
    Case(
      name: "数は、桁の一部が同じでも全体", old: ["var buffer = EventRing(capacity: «64»)"],
      new: ["var buffer = EventRing(capacity: «640»)"]),
    Case(
      name: "語は全体", old: ["renderer.notify(.hooksDid«Emit»)"],
      new: ["renderer.notify(.hooksDid«Flush»)"]),
    Case(
      name: "語に字を足しただけなら、足した字。間の同じ語には付かない", old: ["let item = item.«x»"],
      new: ["let item«s» = item«s».«y»"]),
    Case(
      name: "大文字の並びから字を消しただけなら、消した字", old: ["load(contentsOf: baseURL«s»)"],
      new: ["load(contentsOf: baseURL)"]),
    Case(
      name: "引数の追加", old: ["func applyEmit(_ event: AgentEvent) {"],
      new: ["func applyEmit(_ event: AgentEvent«, coalesce: Bool = true») {"]),
    Case(
      name: "条件の削除は、前の空白から", old: ["var isIdle: Bool { queue.isEmpty« && buffer.count == 0» }"],
      new: ["var isIdle: Bool { queue.isEmpty }"]),
    Case(
      name: "日本語の文に足した字", old: ["/// 溜めた知らせの数（描画の負荷の目安）。"],
      new: ["/// 溜めた知らせの数（描画« 1 コマあたり»の負荷の目安）。"]),
    Case(
      name: "書き換えに挟まれた短い一致は、つなげて 1 つ", old: ["return frame.width(«x + y»)"],
      new: ["return frame.width(«a - b»)"]),
    Case(
      name: "書き換えた語に偶然残った字でも、途切れない", old: ["Text(target.«name»).font(.headline)"],
      new: ["Text(target.«displayName(l10n: l10n)»).font(.headline)"]),
    Case(
      name: "1 語だけの書き換えなら、残る字が短くても足した字", old: ["let id = 1"],
      new: ["let id«entifier» = 1"]),
    Case(
      name: "足した要素の中に元と同じ語があっても、途切れない",
      old: [
        "lineBackgrounds, shapes, decorShapes, overlays.under, highlightShapes«, overlays.over»,"
      ],
      new: [
        "lineBackgrounds, «wide.shapes, »shapes, decorShapes, overlays.under, highlightShapes,"
      ]),
    Case(
      name: "字下げだけの変更は、増えた空白", old: ["  buffer.append(event)"], new: ["  «  »buffer.append(event)"]),
    Case(
      name: "空白だけの変更は、増減した空白", old: ["  case idle«    » = \"idle\""],
      new: ["  «  »case idle = \"idle\""]),
    Case(
      name: "空白どうしの書き換えに挟まれた字には付かない", old: ["x«\t»=«\t»1"],
      new: ["x«    »=«    »1"]),
    Case(
      name: "空白で語の区切り方が変わっても、増減した空白", old: ["} else« »if (ready) {"],
      new: ["} elseif (ready) {"]),
    Case(
      name: "行頭に足した語は、字下げに掛からない", old: ["    makeBuffer(size)"],
      new: ["    «return »makeBuffer(size)"]),
    Case(
      name: "字下げと語の両方が変わっても、変わっていない語には付かない",
      old: ["    guard« let last = tail,» last.merges(event) else { return }"],
      new: ["    «  »guard last.merges(event) else { return }"]),
    Case(
      name: "タブの字下げを空白に変えても、変わっていない語には付かない",
      old: ["«\t»guard« let last = tail,» last.merges(event) else { return }"],
      new: ["«    »guard last.merges(event) else { return }"]),
    Case(
      name: "字下げの字が替わっても、1 語だけの書き換えなら足した字", old: ["«\t»id = makeValue(1)"],
      new: ["«    »id«entifier» = makeValue(1)"]),
    Case(name: "画面の 1 字は割らない", old: ["let mark = \"«👍»\""], new: ["let mark = \"«👍🏽»\""]),
    Case(
      name: "字下げだけを変えた行は、よく似た別の行より優先",
      old: ["  items.append(first)", "  items.append(second)"],
      new: ["  if isReady {", "  «  »items.append(second)", "    items.append(third)", "  }"]),
    Case(
      name: "1 行を 2 行に分けたら、似ている方の 1 行だけ",
      old: ["guard let last = buffer.tail«, last.merges(event)» else { return }"],
      new: [
        "guard let last = buffer.tail else { return }", "guard last.merges(event) else { return }",
      ]),
    Case(
      name: "上に別の行が増えても、似ている行と比べる", old: ["renderer.notify(.hooksDid«Emit»)"],
      new: ["buffer.removeAll()", "renderer.notify(.hooksDid«Flush»)"]),
    Case(
      name: "似ていない行には付かない", old: ["buffer.removeAll()"], new: ["renderer.notify(.hooksDidFlush)"]),
    Case(
      name: "同じ語でも、並びが違う行には付かない", old: ["f(alpha, gamma, delta)"],
      new: ["f(delta, gamma, alpha)"]),
    Case(
      name: "並びの違う行が先にあっても、並びの同じ行と比べる", old: ["case .branches: \"Branches\""],
      new: [
        "case .newBranch: \"New branch\"",
        "case .branches«(let repository)»: \"Branches« · \\(repository)»\"",
      ]),
    Case(
      name: "書き換えの後に何倍もの行を足しても、対応する行どうし", old: (0..<20).map { "let row\($0) = «1»" },
      new: (0..<20).map { "let row\($0) = «2»" } + (0..<120).map { "// note \($0 * 7919)" }),
    Case(
      name: "何百行も続く書き換えでも、対応する行どうし", old: (0..<200).map { "let row\($0) = «1»" },
      new: ["import Foundation"] + (0..<200).map { "let row\($0) = «2»" }),
    Case(
      name: "行末の CR の違いには付かない", old: ["let limit = «64»\r", "let name = value\r"],
      new: ["let limit = «256»", "let name = value"]),
  ]

  func testOnlyTheChangedCharactersAreMarked() {
    for item in Self.cases + Self.containedCases {
      let text = { (lines: [String]) in
        lines.joined(separator: "\n").replacingOccurrences(of: "«", with: "")
          .replacingOccurrences(of: "»", with: "")
      }
      let (old, new) = (text(item.old), text(item.new))
      let pairs = LineComparison(old: TextRope(old), new: TextRope(new), for: .diff).pairs
      XCTAssertEqual(pairs.marked(.old, in: old), item.old, "書き換え前: \(item.name)")
      XCTAssertEqual(pairs.marked(.new, in: new), item.new, "書き換え後: \(item.name)")
    }
  }

  /// 前後の字と同じ字で始まるか終わる変更は、範囲を前後にずらしても同じ変更になる。それでも、足した・消した字だけに地が付く——1 字ずつ
  /// 打つ間も、打っていない閉じ引用符・閉じ括弧・前の文へ、地が動かない。
  func testTheMarkStaysOnTheInsertedCharacters() {
    let cases = [
      (before: "[\"foo\", \"bar\"", inserted: ", \"baz\", \"qux\"", after: "]"),
      (before: "let name = \"foo\"", inserted: " + \"bar\"", after: ""),
      (before: "items.map(parse)", inserted: ".filter(isValid)", after: ""),
      (before: "apply(offset: Int", inserted: ", length: Int", after: ")"),
      (before: "結果が届くと、画面を更新する。", inserted: "古い値は破棄する。", after: ""),
    ]
    for item in cases {
      let plain = item.before + item.after
      for count in 1...item.inserted.count {
        let inserted = item.inserted.prefix(count)
        let long = item.before + inserted + item.after
        let marked = item.before + "«\(inserted)»" + item.after
        let added = LineComparison(old: TextRope(plain), new: TextRope(long), for: .diff).pairs
        XCTAssertEqual(added.marked(.new, in: long), [marked], "足した字")
        let removed = LineComparison(old: TextRope(long), new: TextRope(plain), for: .diff).pairs
        XCTAssertEqual(removed.marked(.old, in: long), [marked], "消した字")
      }
    }
  }

  /// 乱数の書き換えでも、対にした 2 行は、地の付いた字を除けば同じ字になり（変わった字の付け漏れが無い）、地は画面の 1 字
  /// （書記素）の途中で始まりも終わりもしない。途中で切れた範囲は、幅が無く描かれない。
  func testNoChangedCharacterOfAPairIsLeftUnmarked() {
    var random = SeededGenerator(seed: 0x623)
    let pieces = [
      "let ", "count", "maxLen", " = ", "12", "340", " + ", "(", ")", ", ", "  ", "\t", "日本", "の",
      "👍", "👎", "🏽", "👩\u{200D}", "💻", "é", "e", "\u{301}", "ﾊ", "ﾟ", "\r",
    ]
    func line() -> [String] {
      (0..<Int.random(in: 0...12, using: &random)).map { _ in
        pieces[Int.random(in: pieces.indices, using: &random)]
      }
    }
    var marked = 0
    for round in 0..<300 {
      let old = (0..<Int.random(in: 1...8, using: &random)).map { _ in line() }
      var new = old
      for _ in 0..<Int.random(in: 1...6, using: &random) {
        let row = Int.random(in: new.indices, using: &random)
        switch Int.random(in: 0..<8, using: &random) {
        case 0: new.insert(line(), at: row)
        case 1 where new.count > 1: new.remove(at: row)
        case 2: new[row].insert("  ", at: 0)
        default:
          let start = Int.random(in: 0...new[row].count, using: &random)
          let end = min(new[row].count, start + Int.random(in: 0...2, using: &random))
          new[row].replaceSubrange(start..<end, with: line().prefix(2))
        }
      }
      let text = { (lines: [[String]]) in lines.map { $0.joined() }.joined(separator: "\n") }
      let (oldText, newText) = (text(old), text(new))
      let comparison = LineComparison(
        old: TextRope(oldText), new: TextRope(newText), for: .diff)
      let context = "回 \(round): \(oldText.debugDescription) → \(newText.debugDescription)"
      assertPlaceable(comparison, old: oldText, new: newText, context)
      let (oldLines, newLines) = (units(oldText), units(newText))
      for entry in comparison.pairs.entries {
        let changes = comparison.pairs.spans[entry.spans]
        XCTAssertEqual(
          unmarked(oldLines[entry.row.old], changes.map(\.old)),
          unmarked(newLines[entry.row.new], changes.map(\.new)), context)
        let sides = [
          (oldLines[entry.row.old], changes.map(\.old)),
          (newLines[entry.row.new], changes.map(\.new)),
        ]
        for (line, ranges) in sides {
          let ends = ranges.flatMap { [$0.lowerBound, $0.upperBound] }
          XCTAssertTrue(
            graphemeBoundaries(line).isSuperset(of: ends), "範囲の端は書記素の境: \(context)")
        }
        marked += changes.count
      }
    }
    XCTAssertGreaterThan(marked, 300, "前提: 変わった字のある対が数多く出る")
  }

  /// 乱数の書き換えでも、両側の字下げをどう変えても、本文の地は動かない。字下げの変更に引かれて地が広がると、変わっていない語が
  /// 消えた字と増えた字の両方に見える。
  func testTheMarksInTheBodyDoNotDependOnTheIndentation() {
    var random = SeededGenerator(seed: 0x623)
    let pieces = [
      "guard", "let", "last", "items", "item", "value", " ", " ", " ", " = ", ", ", ".", "(", ")",
      "1", "20", "\t", "日本", "の", "。",
    ]
    let indentations = ["", "  ", "    ", "      ", "\t", "\t\t", "\t  "]
    func rest(_ counts: ClosedRange<Int>) -> [String] {
      (0..<Int.random(in: counts, using: &random)).map { _ in
        pieces[Int.random(in: pieces.indices, using: &random)]
      }
    }
    let rewrites = (0..<200).map { _ in
      let old = ["self"] + rest(4...14)
      var new = old
      for _ in 0..<Int.random(in: 1...3, using: &random) {
        let start = Int.random(in: 0..<new.count, using: &random)
        let end = min(new.count, start + Int.random(in: 0...3, using: &random))
        new.replaceSubrange(start..<end, with: (start == 0 ? ["call"] : []) + rest(0...2))
      }
      return (old: old.joined(), new: new.joined())
    }
    let expected = bodyMarks(rewrites, "", "")
    XCTAssertGreaterThan(expected.joined().joined().count, 200, "前提: 変わった字のある対が数多く出る")
    for before in indentations {
      for after in indentations {
        let marks = bodyMarks(rewrites, before, after)
        for (index, rewrite) in rewrites.enumerated() {
          XCTAssertEqual(
            marks[index], expected[index],
            "\(before.debugDescription) → \(after.debugDescription): \(rewrite)")
        }
      }
    }
  }

  /// 書き換えの前に字下げ `before` を、後に `after` を付けたときの、書き換えごとの、両側の本文の地（字下げを除いた桁）。
  private func bodyMarks(
    _ rewrites: [(old: String, new: String)], _ before: String, _ after: String
  ) -> [[[Range<Int>]]] {
    // 書き換えごとに別の区間になるように、変わらない行を挟む。
    let text = { (indentation: String, bodies: [String]) in
      TextRope(
        bodies.enumerated().map { "\(indentation)\($1)\n// \($0)" }.joined(separator: "\n"))
    }
    let pairs = LineComparison(
      old: text(before, rewrites.map(\.old)), new: text(after, rewrites.map(\.new)), for: .diff
    ).pairs
    var result = [[[Range<Int>]]](repeating: [[], []], count: rewrites.count)
    for entry in pairs.entries {
      let changes = pairs.spans[entry.spans]
      result[entry.row.old / 2] = [(before, changes.map(\.old)), (after, changes.map(\.new))]
        .map { indentation, ranges in
          let start = indentation.utf16.count
          return ranges.filter { $0.upperBound > start }
            .map { (max($0.lowerBound, start) - start)..<($0.upperBound - start) }
            .filter { !$0.isEmpty }
        }
    }
    return result
  }

  /// 行 `line` の書記素の境の桁。
  private func graphemeBoundaries(_ line: [UInt16]) -> Set<Int> {
    var column = 0
    let ends = String(decoding: line, as: UTF16.self).map { character in
      column += character.utf16.count
      return column
    }
    return Set(ends + [0])
  }

  /// 地の付かない字（行末の CR は画面に出ない字なので除く）。
  private func unmarked(_ line: [UInt16], _ marked: [Range<Int>]) -> [UInt16] {
    var rest = line
    if rest.last == 0x0D { rest.removeLast() }
    for range in marked.reversed() { rest.removeSubrange(range.clamped(to: 0..<rest.count)) }
    return rest
  }

  /// 比べる量が上限を越える書き換えには、行の区間だけを出す（裏の計算が終わらず、検索や diff の更新が待たされるのと、行の対を
  /// 選ぶ計算が桁あふれでアプリを止めるのを防ぐ）。
  /// 打ち切りは時間ではなく量で決めるので、同じ本文ならいつでも同じ結果になる。
  func testRewritesBeyondTheLimitsKeepTheHunksWithoutMarks() {
    let word = String(repeating: "a", count: LinePairing.maximumUnits / 2 - 2)
    let characters = (0..<2 * SequenceDiff.maximumEdits).map { UInt16(0x4E00 + $0) }
    let rewritten = { (count: Int) -> String in
      var line = characters
      for k in 0..<count { line[k * 3] += 0x1000 }
      return String(decoding: line, as: UTF16.self)
    }
    let edits = SequenceDiff.maximumEdits / 2
    let original = String(decoding: characters, as: UTF16.self)
    let indented = { (count: Int) in
      Array(repeating: "  x", count: count).joined(separator: "\n")
    }
    let rest = LinePairing.maximumLines - 1
    let words = { (space: String) in
      Array(repeating: "a", count: SequenceDiff.maximumEdits + 2).joined(separator: space)
    }
    let cases = [
      (name: "字数の合計が上限", old: word + " 1", new: word + " 2", isMarked: true),
      (name: "字数の合計が上限を越える", old: word + " 1", new: word + " 22", isMarked: false),
      (name: "1 行の中の変更が上限", old: original, new: rewritten(edits), isMarked: true),
      (name: "1 行の中の変更が上限を越える", old: original, new: rewritten(edits + 1), isMarked: false),
      (name: "字下げを含めて上限", old: original, new: "  " + rewritten(edits - 1), isMarked: true),
      (
        name: "字下げを含めて上限を越える", old: original, new: "   " + rewritten(edits - 1), isMarked: false
      ),
      (name: "空白だけの変更は上限を越えても地が付く", old: words(" "), new: words("  "), isMarked: true),
      (name: "行の数の合計が上限", old: "x", new: indented(rest), isMarked: true),
      (name: "行の数の合計が上限を越える", old: "x", new: indented(rest + 1), isMarked: false),
    ]
    for item in cases {
      let comparison = LineComparison(
        old: TextRope(item.old), new: TextRope(item.new), for: .diff)
      let all = LineHunk(old: 0..<units(item.old).count, new: 0..<units(item.new).count)
      XCTAssertEqual(comparison.hunks, [all], item.name)
      XCTAssertEqual(!comparison.pairs.spans.isEmpty, item.isMarked, item.name)
    }
  }
}

extension LinePairs {
  /// 側 `side` の本文 `text` の行を返す。変わった字は `«` と `»` で囲む（空の範囲と本文の外の行は画面に出ないので囲まない）。
  func marked(_ side: LinePair.Side, in text: String) -> [String] {
    var lines = units(text)
    for entry in entries {
      let row = side == .old ? entry.row.old : entry.row.new
      guard lines.indices.contains(row) else { continue }
      for change in spans[entry.spans].reversed() {
        let columns = (side == .old ? change.old : change.new).clamped(to: 0..<lines[row].count)
        guard !columns.isEmpty else { continue }
        lines[row].insert(contentsOf: "»".utf16, at: columns.upperBound)
        lines[row].insert(contentsOf: "«".utf16, at: columns.lowerBound)
      }
    }
    return lines.map { String(decoding: $0, as: UTF16.self) }
  }
}

/// 本文の行ごとの UTF-16 の列。
private func units(_ text: String) -> [[UInt16]] {
  text.utf16.split(separator: 0x0A, omittingEmptySubsequences: false).map(Array.init)
}

/// 対と範囲が、面に置ける形か——対は両側とも昇順で、両側の行が同じ区間に入り、範囲は昇順で交わらず、行の中に収まる。
func assertPlaceable(
  _ comparison: LineComparison, old: String, new: String, _ context: String,
  file: StaticString = #filePath, line: UInt = #line
) {
  let (oldLines, newLines) = (units(old), units(new))
  var next = (old: 0, new: 0)
  for entry in comparison.pairs.entries {
    let row = entry.row
    XCTAssertTrue(
      row.old >= next.old && row.new >= next.new, "対は両側とも昇順: \(context)", file: file, line: line)
    next = (row.old + 1, row.new + 1)
    XCTAssertTrue(
      comparison.hunks.contains {
        $0.oldLines.contains(row.old) && $0.newLines.contains(row.new)
      }, "対の両側の行は同じ区間: \(context)", file: file, line: line)
    guard oldLines.indices.contains(row.old), newLines.indices.contains(row.new) else {
      return XCTFail("対は本文の中: \(context)", file: file, line: line)
    }
    var end = (old: 0, new: 0)
    for change in comparison.pairs.spans[entry.spans] {
      XCTAssertTrue(
        change.old.lowerBound >= end.old && change.new.lowerBound >= end.new,
        "範囲は両側とも昇順: \(context)", file: file, line: line)
      end = (change.old.upperBound, change.new.upperBound)
    }
    XCTAssertTrue(
      end.old <= oldLines[row.old].count && end.new <= newLines[row.new].count,
      "範囲は行の中: \(context)", file: file, line: line)
  }
}
