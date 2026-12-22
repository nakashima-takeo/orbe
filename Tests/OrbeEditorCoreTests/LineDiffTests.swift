import XCTest

@testable import OrbeEditorCore

/// 行差分——追加・削除・変更の区間が `@@ -a,b +c,d @@` の形で出る。壊れると git ガター（u5）が
/// 違う行に印を付ける。
final class LineDiffTests: XCTestCase {
  private func hunk(_ oldStart: Int, _ oldCount: Int, _ newStart: Int, _ newCount: Int) -> LineHunk
  {
    LineHunk(oldStart: oldStart, oldCount: oldCount, newStart: newStart, newCount: newCount)
  }

  func testIdenticalTextsHaveNoHunks() {
    XCTAssertEqual(LineDiff.hunks(base: "a\nb\n", current: TextRope("a\nb\n")), [])
    XCTAssertEqual(LineDiff.hunks(base: "", current: TextRope("")), [])
  }

  func testInsertionDeletionAndModification() {
    XCTAssertEqual(
      LineDiff.hunks(base: "a\nb\nc\n", current: TextRope("a\nb\nx\ny\nc\n")), [hunk(2, 0, 3, 2)],
      "追加は old 側が 0 件で直前の行を指す")
    XCTAssertEqual(
      LineDiff.hunks(base: "a\nb\nc\n", current: TextRope("a\nc\n")), [hunk(2, 1, 1, 0)],
      "削除は new 側が 0 件で直前の行を指す")
    XCTAssertEqual(
      LineDiff.hunks(base: "a\nb\nc\n", current: TextRope("a\nB\nc\n")), [hunk(2, 1, 2, 1)],
      "変更は両側 1 件")
    XCTAssertEqual(
      LineDiff.hunks(base: "a\n", current: TextRope("x\na\n")), [hunk(0, 0, 1, 1)], "先頭への追加は 0 行目の後"
    )
    XCTAssertEqual(LineDiff.hunks(base: "x\na\n", current: TextRope("a\n")), [hunk(1, 1, 0, 0)])
  }

  func testAdjacentChangesMergeIntoOneHunkAndDistantOnesStaySeparate() {
    XCTAssertEqual(
      LineDiff.hunks(base: "a\nb\nc\nd\n", current: TextRope("a\nB\nC\nX\nd\n")),
      [hunk(2, 2, 2, 3)],
      "隣り合う削除と追加は 1 つの変更区間")
    XCTAssertEqual(
      LineDiff.hunks(base: "a\nb\nc\nd\ne\n", current: TextRope("A\nb\nc\nd\nE\n")),
      [hunk(1, 1, 1, 1), hunk(5, 1, 5, 1)], "離れた変更は別の区間")
  }

  func testTrailingNewlineAndCarriageReturnCount() {
    XCTAssertEqual(
      LineDiff.hunks(base: "a\nb\n", current: TextRope("a\nb")), [hunk(3, 1, 2, 0)],
      "末尾の改行を消すのは最後の空の行の削除")
    XCTAssertEqual(
      LineDiff.hunks(base: "a", current: TextRope("a\nb")), [hunk(1, 0, 2, 1)],
      "改行の無い最終行の後ろに足した行だけが追加")
    XCTAssertEqual(
      LineDiff.hunks(base: "a", current: TextRope("a\n")), [hunk(1, 0, 2, 1)],
      "末尾の改行を足すのは空の行の追加")
    XCTAssertEqual(
      LineDiff.hunks(base: "a\n", current: TextRope("a\nb")), [hunk(2, 1, 2, 1)],
      "末尾の空の行に打てば、その行の変更")
    XCTAssertEqual(
      LineDiff.hunks(base: "a\r\nb\r\n", current: TextRope("a\r\nb\r\n")), [], "CRLF はそのまま比べる")
    XCTAssertEqual(
      LineDiff.hunks(base: "a\r\nb\r\n", current: TextRope("a\nb\n")), [hunk(1, 2, 1, 2)],
      "CRLF と LF は違う行（正規化しない）")
  }

  /// 空の本文（空の行 1 つ）と比べると、改行で終わる本文なら中身の行だけが追加・削除で、改行で終わらない本文は空の
  /// 行がその行に替わった変更。空の本文の 1 行は先頭か末尾の空の行とだけ対応し、途中の空の行には結ばない。どの入口
  /// （ガターの底と本文・2 つの写し）のどちらの側が空でも同じ。
  func testTheEmptyTextIsOneEmptyLine() {
    let empty = TextRope()
    let cases: [(text: String, added: LineHunk)] = [
      ("a", hunk(1, 1, 1, 1)), ("a\n", hunk(0, 0, 1, 1)), ("\na", hunk(1, 0, 2, 1)),
      ("a\n\nb", hunk(1, 1, 1, 3)),
    ]
    for (text, added) in cases {
      let removed = hunk(added.newStart, added.newCount, added.oldStart, added.oldCount)
      XCTAssertEqual(LineDiff.hunks(base: "", current: TextRope(text)), [added], text)
      XCTAssertEqual(LineDiff.hunks(base: text, current: empty), [removed], text)
      XCTAssertEqual(
        LineDiff.hunks(old: empty, new: TextRope(text), limit: .edits(10)), [added], text)
      XCTAssertEqual(
        LineDiff.hunks(old: TextRope(text), new: empty, limit: .edits(10)), [removed], text)
    }
  }

  /// 改行で終わる本文どうしなら、末尾の空の行は両側で揃う——末尾に空の行で始まる塊を足すと、足した塊が追加になる
  /// （git と同じ位置）。
  func testTheTrailingEmptyLinesOfNewlineEndedTextsPair() {
    XCTAssertEqual(LineDiff.hunks(base: "a\n", current: TextRope("a\n\nb\n")), [hunk(1, 0, 2, 2)])
    XCTAssertEqual(
      LineDiff.hunks(base: "func a() {}\n", current: TextRope("func a() {}\n\nfunc b() {}\n")),
      [hunk(1, 0, 2, 2)])
    XCTAssertEqual(
      LineDiff.hunks(base: "a\nb\n", current: TextRope("a\nb\n\n")), [hunk(2, 0, 3, 1)])
    XCTAssertEqual(LineDiff.hunks(base: "a\n\nb\n", current: TextRope("a\n")), [hunk(2, 2, 1, 0)])
  }

  /// 塊 `block` を足す・消す例。`before` と `after` は、その前後の行。
  private struct Case {
    let name: String
    let before: String
    let block: String
    let after: String
  }

  /// 前後と同じ行（閉じ括弧・空行・説明コメント）を持つ塊を足す・消すと、その塊の行だけが追加・削除になる。変更がその
  /// 塊だけの本文でも、ほかの行も変わった本文でも、字下げがタブでも、改行が CRLF でも同じ。
  func testAnAddedOrRemovedBlockIsExactlyItsOwnHunk() {
    let cases = [
      Case(
        name: "前後と同じ説明コメントの付いた関数", before: "/// 説明\nfunc a() {}\n\n",
        block: "/// 説明\nfunc b() {}\n\n", after: "/// 説明\nfunc c() {}\n"),
      Case(
        name: "直前の関数と同じ行（空行を含む）で終わる、末尾の関数",
        before: "func a() {\n  open()\n\n  run()\n}\n",
        block: "\nfunc b() {\n  open()\n\n  run()\n}\n", after: ""),
      Case(
        name: "型の中の、本文に空行のあるメソッド",
        before: "class A {\n  func a() {\n    open()\n\n    run()\n  }\n",
        block: "  func b() {\n    open()\n\n    run()\n  }\n", after: "}\n"),
      Case(
        name: "次の要素と同じ行で始まる、配列の要素", before: "[\n",
        block: "  {\n    \"kind\": 1\n  },\n", after: "  {\n    \"kind\": 1\n  }\n]\n"),
      Case(
        name: "直前の 2 文と同じ行で終わる、空行を挟まない 2 文", before: "  open(a)\n  close()\n",
        block: "  open(b)\n  close()\n", after: "  done()\n"),
    ]
    let styles: [(name: String, apply: (String) -> String)] = [
      ("空白と LF", { $0 }), ("タブ", { $0.replacingOccurrences(of: "  ", with: "\t") }),
      ("CRLF", { $0.replacingOccurrences(of: "\n", with: "\r\n") }),
    ]
    for item in cases {
      let start = 1 + item.before.filter { $0 == "\n" }.count
      let count = item.block.filter { $0 == "\n" }.count
      for style in styles {
        for changesFirstLine in [false, true] {
          let without = style.apply("版 1\n" + item.before + item.after)
          let with = style.apply(
            (changesFirstLine ? "版 2\n" : "版 1\n") + item.before + item.block + item.after)
          let first = changesFirstLine ? [hunk(1, 1, 1, 1)] : []
          let label = "\(item.name)（\(style.name)・ほかの行の変更\(changesFirstLine ? "あり" : "なし")）"
          XCTAssertEqual(
            LineDiff.hunks(old: without, new: with), first + [hunk(start, 0, start + 1, count)],
            "追加: \(label)")
          XCTAssertEqual(
            LineDiff.hunks(old: with, new: without), first + [hunk(start + 1, count, start, 0)],
            "削除: \(label)")
        }
      }
    }
  }

  /// 上下の行の変更と一緒に塊を足す・消すと、差分がその塊をいくつかの区間に割っても、1 つの追加・削除になる。
  func testABlockSplitByTheDiffBecomesOneHunk() {
    let cases = [
      Case(
        name: "閉じ括弧で 2 つに割れる関数", before: "func a() {\n  if x {\n    one()\n  }\n}\n\n",
        block: "func b() {\n  if y {\n    two()\n  }\n  three()\n}\n\n",
        after: "func c() {\n  four()\n}\n"),
      Case(
        name: "3 つに割れる、空行のある関数", before: "\nfunc f() {\n\n  run()\n}\n\n",
        block: "func f() {\n  run()\n\n  go()\n}\n\n", after: "func c() {\n  go()\n}\n\n"),
      Case(
        name: "3 つに割れ、隣の 2 つだけをつなぐと切れ目が悪くなる関数",
        before: "\nfunc a() {\n  open()\n\n  run()\n\n  run()\n}\n\n",
        block: "func f() {\n  run()\n}\n\n", after: "func f() {\n  open()\n  close()\n}\n\n"),
      Case(
        name: "3 つに割れ、説明コメントの区間が次の区間と接しない関数",
        before: "\nfunc a() {\n  go()\n}\n\n",
        block: "/// 説明\nfunc f() {\n  open()\n}\n\n", after: "func f() {\n\n  run()\n}\n"),
      Case(
        name: "1 行の要素で始まる、配列の 3 つの要素", before: "[\n  Case(\n    \"a\",\n      n: 1),\n",
        block:
          "  Case(\"b\"),\n  Case(\n    \"c\",\n      n: 2),\n  Case(\n    \"d\",\n      n: 2),\n",
        after: "  Case(\n    \"e\",\n      n: 3),\n]\n"),
    ]
    for item in cases {
      let lines = { (text: String) in text.filter { $0 == "\n" }.count }
      let (start, count) = (1 + lines(item.before), lines(item.block))
      let end = start + lines(item.after) + 1
      let without = "版 1\n" + item.before + item.after + "終 1\n"
      let with = "版 2\n" + item.before + item.block + item.after + "終 2\n"
      XCTAssertEqual(
        LineDiff.hunks(old: without, new: with),
        [hunk(1, 1, 1, 1), hunk(start, 0, start + 1, count), hunk(end, 1, end + count, 1)],
        "追加: \(item.name)")
      XCTAssertEqual(
        LineDiff.hunks(old: with, new: without),
        [hunk(1, 1, 1, 1), hunk(start + 1, count, start, 0), hunk(end + count, 1, end, 1)],
        "削除: \(item.name)")
    }
  }

  /// 関数の最後に足した 1 行と、その次に足した関数は、差分が関数を 2 つに割っても、別々の追加・削除のまま（つなぐと、
  /// 元からある閉じ括弧が入り、足した関数の閉じ括弧が外れる）。
  func testABlockIsNotJoinedToASeparateChangeInTheBlockBefore() {
    let before = "func a() {\n  open()\n"
    let after = "func f() {\n\n  run()\n}\n"
    let without = "版 1\n" + before + "}\n\n" + after + "終 1\n"
    let with =
      "版 2\n" + before + "  log()\n}\n\nfunc f() {\n  close()\n  run()\n  run()\n}\n\n" + after
      + "終 2\n"
    XCTAssertEqual(
      LineDiff.hunks(old: without, new: with),
      [hunk(1, 1, 1, 1), hunk(3, 0, 4, 1), hunk(5, 0, 7, 6), hunk(10, 1, 17, 1)])
    XCTAssertEqual(
      LineDiff.hunks(old: with, new: without),
      [hunk(1, 1, 1, 1), hunk(4, 1, 3, 0), hunk(7, 6, 5, 0), hunk(17, 1, 10, 1)])
  }

  /// 足した関数と、その次の関数の先頭に足した 1 行も、別々の追加・削除のまま（つなぐと、足した関数の最初の行が外れ、
  /// 元からある関数の最初の行が入る）。
  func testABlockIsNotJoinedToASeparateChangeInTheBlockAfter() {
    let before = "func a() {\n  go()\n}\n\n"
    let without = "版 1\n" + before + "func f() {\n  run()\n}\n終 1\n"
    let with =
      "版 2\n" + before + "func f() {\n  go()\n  go()\n}\n\nfunc f() {\n  log()\n  run()\n}\n終 2\n"
    XCTAssertEqual(
      LineDiff.hunks(old: without, new: with),
      [hunk(1, 1, 1, 1), hunk(5, 0, 6, 5), hunk(6, 0, 12, 1), hunk(9, 1, 15, 1)])
    XCTAssertEqual(
      LineDiff.hunks(old: with, new: without),
      [hunk(1, 1, 1, 1), hunk(6, 5, 5, 0), hunk(12, 1, 6, 0), hunk(15, 1, 9, 1)])
  }

  /// 閉じ括弧の行から始まる抜粋どうしでも、足した・消した文だけが追加・削除になる。
  func testTheFirstLineOfAnExcerptStaysContext() {
    let without = "    }\n    if b {\n"
    let with = "    }\n    if a {\n      run()\n    }\n    if b {\n"
    XCTAssertEqual(LineDiff.hunks(old: without, new: with), [hunk(1, 0, 2, 3)])
    XCTAssertEqual(LineDiff.hunks(old: with, new: without), [hunk(2, 3, 1, 0)])
  }

  /// 空行の後の同じ行の並びに同じ行を足すと、並びの長さに依らず、空行の直後の行が追加になる。
  func testALineAddedToARunOfTheSameLineIsPlacedAlikeForAnyRunLength() {
    for count in 1...4 {
      let run = String(repeating: "  x\n", count: count)
      XCTAssertEqual(
        LineDiff.hunks(old: "a\n\n" + run + "  y\n", new: "a\n\n  x\n" + run + "  y\n"),
        [hunk(2, 0, 3, 1)], "\(count) 行の並び")
    }
  }

  /// 行の同一性はバイト列——正準等価（NFC の é と NFD の e + 結合アクセント）は違う行。git と同じ見方。
  func testLinesCompareAsBytesNotCanonicalEquivalence() {
    let nfc = "caf\u{E9}\n"
    let nfd = "cafe\u{301}\n"
    XCTAssertEqual(nfc, nfd, "前提: String としては等しい")
    XCTAssertEqual(LineDiff.hunks(base: nfc, current: TextRope(nfd)), [hunk(1, 1, 1, 1)])
    XCTAssertEqual(LineDiff.hunks(base: nfc, current: TextRope(nfc)), [])
  }

  /// 共通部分を落とした残りが上限を超えると、残り全体を 1 つの変更区間にする（二乗の時間を避ける）。
  /// 残りの中に離れた 2 箇所の変更を置く——Myers なら 2 区間、畳めば 1 区間に割れるので、上限の値・
  /// `<=` の境界・畳む分岐の 3 つがどれも守られる。
  func testLargeReplacementCollapsesButAtTheLimitStillDiffs() {
    let n = LineDiff.maximumComparedLines
    func text(_ count: Int, changingEnds: Bool) -> String {
      let lines = (0..<count).map { i -> String in
        changingEnds && (i == 0 || i == count - 1) ? "new \(i)\n" : "old \(i)\n"
      }
      return "keep\n" + lines.joined() + "tail\n"
    }
    XCTAssertEqual(
      LineDiff.hunks(
        base: text(n, changingEnds: false), current: TextRope(text(n, changingEnds: true))),
      [hunk(2, n, 2, n)], "残り 2n 行 > 上限: 1 区間に畳む")
    XCTAssertEqual(
      LineDiff.hunks(
        base: text(n / 2, changingEnds: false), current: TextRope(text(n / 2, changingEnds: true))),
      [hunk(2, 1, 2, 1), hunk(n / 2 + 1, 1, n / 2 + 1, 1)], "残り n 行 = 上限: 差分を取る")
  }

  /// 上限を超える片側だけの変化（大きな貼り付け・index 版が空）でも、件数 0 の側は直前の行を指す。
  func testLargeOneSidedChangesKeepTheZeroCountConvention() {
    let n = LineDiff.maximumComparedLines + 500
    let block = (0..<n).map { "line \($0)\n" }.joined()
    XCTAssertEqual(
      LineDiff.hunks(base: "keep\n", current: TextRope("keep\n" + block)), [hunk(1, 0, 2, n)])
    XCTAssertEqual(
      LineDiff.hunks(base: "keep\n" + block, current: TextRope("keep\n")), [hunk(2, n, 1, 0)])
    XCTAssertEqual(LineDiff.hunks(base: "", current: TextRope(block)), [hunk(0, 0, 1, n)])
  }

  /// 上限は呼び手が渡せる。残りの行数で切る上限は、離れた 2 か所の変更でも残りが大きければ 1 区間に畳む。編集の数で切る
  /// 上限は、残りが大きくても編集が上限以下なら行ごとに取り、越えれば 1 区間に畳む（上限ちょうどは取る）。2 つの写しどうし
  /// でも同じ規則。
  func testTheLimitIsTheCallersAndEditsBoundTheWork() {
    let n = LineDiff.maximumComparedLines
    let old = (0..<n).map { "old \($0)\n" }.joined()
    let new = (0..<n).map { $0 == 3 ? "new \($0)\n" : "old \($0)\n" }.joined() + "added\n"
    XCTAssertEqual(
      LineDiff.hunks(base: old, current: TextRope(new), limit: .lines(n)),
      [hunk(4, n - 3, 4, n - 2)],
      "残りの行数の上限を越えると 1 区間に畳む")
    let wide = [hunk(4, 1, 4, 1), hunk(n, 0, n + 1, 1)]
    XCTAssertEqual(
      LineDiff.hunks(base: old, current: TextRope(new), limit: .edits(3)), wide, "編集 3 つ")
    XCTAssertEqual(LineDiff.hunks(old: TextRope(old), new: TextRope(new), limit: .edits(3)), wide)
    XCTAssertEqual(
      LineDiff.hunks(base: old, current: TextRope(new), limit: .edits(2)),
      [hunk(4, n - 3, 4, n - 2)],
      "編集の上限を越えると 1 区間に畳む")
  }

  /// `String` 同士の行差分は `TextRope` 版と完全に一致する（空・末尾改行・CRLF・NFC/NFD・上限）。
  func testStringPairMatchesTextRopeDiff() {
    struct Pair {
      let old: String
      let new: String
      let limit: LineDiff.Limit
    }
    let pairs: [Pair] = [
      Pair(old: "", new: "", limit: .edits(10)),
      Pair(old: "", new: "a\nb\n", limit: .edits(10)),
      Pair(old: "a\nb\n", new: "", limit: .edits(10)),
      Pair(old: "", new: "\na", limit: .edits(10)),
      Pair(old: "", new: "a\n\nb", limit: .edits(10)),
      Pair(old: "a\nb\nc\n", new: "a\nB\nx\nc\n", limit: .edits(10)),
      Pair(old: "a\r\nb\r\n", new: "a\nb\n", limit: .edits(10)),
      Pair(old: "caf\u{E9}\n", new: "cafe\u{301}\n", limit: .edits(10)),
      Pair(old: "a\nb\n", new: "a\nb", limit: .edits(10)),
      Pair(old: "a\nb\nc\nd\ne\n", new: "A\nb\nc\nd\nE\n", limit: .edits(2)),
    ]
    for pair in pairs {
      XCTAssertEqual(
        LineDiff.hunks(old: pair.old, new: pair.new, limit: pair.limit),
        LineDiff.hunks(old: TextRope(pair.old), new: TextRope(pair.new), limit: pair.limit),
        "\(pair.old.debugDescription) -> \(pair.new.debugDescription)")
    }
  }
}
