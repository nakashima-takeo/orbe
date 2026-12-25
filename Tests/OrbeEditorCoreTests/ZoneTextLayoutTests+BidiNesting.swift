import AppKit
import XCTest

@testable import OrbeEditorCore

extension ZoneTextLayoutTests {
  func testBidiControlsBeyondNestingLimitDoNotCloseValidLevels() throws {
    let base124 = alternatingEmbeddings(124)
    let overflowEmbedding = try assertOrderPair(
      prefix: base124 + "\u{202E}\u{202D}\u{202C}",
      middle: "\u{202C}")
    XCTAssertTrue(overflowEmbedding.firstReversed, "超過埋め込みに対応する PDF は 125 段目の RLO を閉じない")
    XCTAssertFalse(overflowEmbedding.secondReversed, "次の PDF で 125 段目の RLO が閉じる")

    let overflowIsolate = try assertSingleOrder(
      prefix: base124 + "\u{202E}\u{2066}\u{202D}\u{202C}\u{202C}\u{2069}")
    XCTAssertTrue(overflowIsolate, "超過 isolate 内の PDF と対応する PDI は 125 段目の RLO を閉じない")

    let base122 = alternatingEmbeddings(122)
    let afterPdiOnly = try assertSingleOrder(
      prefix: base122 + "\u{202E}\u{2066}\u{202B}\u{202A}\u{2069}")
    XCTAssertTrue(afterPdiOnly, "前提: PDI だけでは 123 段目の RLO が残る")

    let afterPdiAndPdf = try assertSingleOrder(
      prefix: base122 + "\u{202E}\u{2066}\u{202B}\u{202A}\u{2069}\u{202C}")
    XCTAssertFalse(afterPdiAndPdf, "PDI が超過埋め込み数を初期化し、直後の PDF が 123 段目の RLO を閉じる")
  }

  func testExcessiveOpenBidiControlsCapCompositionGrowth() throws {
    for control in ["\u{2067}", "\u{202E}"] {
      let small = try XCTUnwrap(
        ZoneTextLayout.typeset(
          styled(["abc ", String(repeating: control, count: 200) + "x", " def"], padding: padding),
          width: 500
        ).lines.first)
      let large = try XCTUnwrap(
        ZoneTextLayout.typeset(
          styled(
            ["abc ", String(repeating: control, count: 2_000) + "x", " def"], padding: padding),
          width: 500
        ).lines.first)
      let smallOverhead = small.composition.count - small.composition.range.count
      let largeOverhead = large.composition.count - large.composition.range.count
      XCTAssertLessThanOrEqual(smallOverhead, 125 + 4, "コード内の閉じ制御字は 125 段以内に収まる")
      XCTAssertEqual(largeOverhead, smallOverhead, "開き制御字を 10 倍にしても追加単位数は増えない")
    }

    let plainStyle = ZoneTextStyle(font: font, color: .white)
    let body = String(repeating: "word ", count: 1_000)
    let smallWindowLine = try XCTUnwrap(
      ZoneTextLayout.typeset(
        ZoneStyledText([(String(repeating: "\u{2067}", count: 200) + body, plainStyle)]),
        width: 200
      ).lines.first { $0.composition.range.lowerBound > 0 },
      "前提: 4,096 字境界を超えた窓の行がある")
    let largeWindowLine = try XCTUnwrap(
      ZoneTextLayout.typeset(
        ZoneStyledText([(String(repeating: "\u{2067}", count: 2_000) + body, plainStyle)]),
        width: 200
      ).lines.first { $0.composition.range.lowerBound > 0 },
      "前提: 4,096 字境界を超えた窓の行がある")
    let smallCarry = smallWindowLine.composition.count - smallWindowLine.composition.range.count
    let largeCarry = largeWindowLine.composition.count - largeWindowLine.composition.range.count
    XCTAssertLessThanOrEqual(smallCarry, 125, "窓先頭へ引き継ぐ開き制御字は 125 段以内に収まる")
    XCTAssertEqual(largeCarry, smallCarry, "開き制御字を 10 倍にしても窓の引き継ぎ単位数は増えない")

    let huge = String(repeating: "\u{2067}", count: 20_000) + "end"
    let hugeLines = ZoneTextLayout.typeset(ZoneStyledText([(huge, plainStyle)]), width: 300).lines
    XCTAssertEqual(NSMaxRange(try XCTUnwrap(hugeLines.last).range), huge.utf16.count)
  }

  func testBidiNestingBeyondLimitMatchesWholeParagraphAcrossWindows() throws {
    let base124 = alternatingEmbeddings(124)
    let body = String(repeating: "word ", count: 1_000)
    let plain = ZoneTextStyle(font: font, color: .white)
    let firstStyle = ZoneTextStyle(font: font, color: .red)
    let secondStyle = ZoneTextStyle(font: font, color: .blue)
    let thirdStyle = ZoneTextStyle(font: font, color: .green)
    let fourthStyle = ZoneTextStyle(font: font, color: .yellow)

    let cases = [
      OverflowPair(label: "超過埋め込み", opener: "\u{202D}", closer: "\u{202C}"),
      OverflowPair(label: "超過 isolate", opener: "\u{2066}", closer: "\u{2069}"),
    ]
    for item in cases {
      let text = ZoneStyledText([
        (base124 + "\u{202E}" + String(repeating: item.opener, count: 50) + body, plain),
        (String(repeating: item.closer, count: 50), plain),
        ("aaa", firstStyle),
        ("bbb", secondStyle),
        ("\u{202C} ", plain),
        ("ccc", thirdStyle),
        ("ddd", fourthStyle),
      ])
      let windowed = ZoneTextLayout.typeset(text, width: 300)
      let whole = ZoneTextLayout.typeset(text, width: 300, window: 1 << 20)
      XCTAssertEqual(
        lineSnapshots(windowed), lineSnapshots(whole), "\(item.label): 窓分割と全文一括が一致する")
      XCTAssertTrue(
        try isReversed(in: windowed.lines, first: 2, second: 3),
        "\(item.label): 窓境界をまたいでも超過閉じが 125 段目の RLO を閉じない")
      XCTAssertFalse(
        try isReversed(in: windowed.lines, first: 5, second: 6),
        "\(item.label): 次の PDF で 125 段目の RLO が閉じる")
    }
  }

  func testParagraphSeparatorsResetOpenBidiControlsAcrossWindowsAndInlineCode() throws {
    let base124 = alternatingEmbeddings(124)
    let plain = ZoneTextStyle(font: font, color: .white)
    let firstStyle = ZoneTextStyle(font: font, color: .red)
    let secondStyle = ZoneTextStyle(font: font, color: .blue)
    let codeStyle = ZoneTextStyle(font: mono, color: .red, padding: padding)

    let separatorPlain = ZoneStyledText([
      (
        base124 + "\u{202E}" + String(repeating: "\u{202D}", count: 20)
          + String(repeating: "word ", count: 900) + "\u{2029}"
          + String(repeating: "word ", count: 200),
        plain
      ),
      ("aaa", firstStyle),
      ("bbb", secondStyle),
    ])
    let separatorWindowed = ZoneTextLayout.typeset(separatorPlain, width: 300)
    let separatorWhole = ZoneTextLayout.typeset(separatorPlain, width: 300, window: 1 << 20)
    XCTAssertEqual(lineSnapshots(separatorWindowed), lineSnapshots(separatorWhole))
    XCTAssertFalse(
      try isReversed(in: separatorWindowed.lines, first: 1, second: 2),
      "段落区切り文字の後は 125 段目の RLO が初期化される")

    let codeSeparatorAcrossWindows = ZoneStyledText([
      ("\u{202E}", plain),
      ("x\ry", codeStyle),
      (String(repeating: "word ", count: 1_000), plain),
      ("aaa", firstStyle),
      ("bbb", secondStyle),
    ])
    let codeWindowed = ZoneTextLayout.typeset(codeSeparatorAcrossWindows, width: 300)
    let codeWhole = ZoneTextLayout.typeset(codeSeparatorAcrossWindows, width: 300, window: 1 << 20)
    XCTAssertEqual(
      lineSnapshots(codeWindowed), lineSnapshots(codeWhole),
      "コード内の段落区切りで外側の引き継ぎも初期化される")
    XCTAssertFalse(try isReversed(in: codeWindowed.lines, first: 3, second: 4))

    let codeSeparatorSameWindow = ZoneStyledText([
      (base124 + "\u{202E}" + String(repeating: "\u{202D}", count: 5), plain),
      ("x\ry", codeStyle),
      ("\u{202E}", plain),
      ("aaa", firstStyle),
      ("bbb", secondStyle),
    ])
    let sameWindowLines = ZoneTextLayout.typeset(codeSeparatorSameWindow, width: 300).lines
    XCTAssertTrue(
      try isReversed(in: sameWindowLines, first: 3, second: 4),
      "コード内の段落区切りで外側の満タン状態が初期化され、直後の RLO が有効になる")
  }

  func testInlineCodeWithExcessiveAndUnmatchedBidiControlsPreservesIsolationWrappingAndRuns() throws
  {
    for (name, control) in [("200段の RLI", "\u{2067}"), ("200段の RLO", "\u{202E}")] {
      let parts = ["abc ", String(repeating: control, count: 200) + "x", " def ghi"]
      let string = parts.joined()
      let lines = ZoneTextLayout.typeset(styled(parts, padding: padding), width: 500).lines
      XCTAssertEqual(lines.map(\.range), [NSRange(location: 0, length: string.utf16.count)], name)
      let line = try XCTUnwrap(lines.first)
      XCTAssertEqual(misplaced(line, code: 1), [], name)
      let tail = line.runs.filter { $0.style == 2 }.flatMap(\.xs).map(CGFloat.init)
      XCTAssertEqual(tail, tail.sorted(), "\(name): コード外の並びへ漏洩しない")
      let ground = try XCTUnwrap(line.spans(of: 1).first)
      let start = parts[0].utf16.count
      let edges = [start, start + parts[1].utf16.count]
      for x in [ground.lowerBound + 1, ground.upperBound - 1] {
        XCTAssertTrue(edges.contains(line.offset(atX: x)), "\(name): 余白の当たりがコード端に着地する")
      }
    }

    let plain = ZoneTextStyle(font: font, color: .white)
    let overflowPrefix = String(repeating: "\u{202A}", count: 125)
    let wrapSource = overflowPrefix + "あいう\u{202A}えお"
    let threeCharsWidth =
      ZoneTextLayout.width([ZoneTextRun("あいう", font: font, color: .white)]) + 1
    let wrapped = ZoneTextLayout.typeset(
      ZoneStyledText([(wrapSource, plain)]), width: threeCharsWidth
    ).lines
    XCTAssertEqual(
      wrapped.map(\.range),
      [
        NSRange(location: 0, length: overflowPrefix.utf16.count + 4),
        NSRange(location: overflowPrefix.utf16.count + 4, length: 2),
      ],
      "上限超過で無害化された制御文字は前後の改行を禁止しない")

    let interleaved =
      String(repeating: "\u{202E}", count: 130)
      + String(repeating: "a\u{202E}", count: 30)
      + String(repeating: "b\u{2069}", count: 30)
    let interleavedLine = try XCTUnwrap(
      ZoneTextLayout.typeset(styled(["abc ", interleaved, " def"], padding: padding), width: 1_000)
        .lines.first)
    XCTAssertLessThanOrEqual(
      interleavedLine.runs.filter { $0.style == 1 }.count, 4,
      "無効化された制御文字ごとにコード内のグリフランが分断されない")

    let digitOne = ZoneTextStyle(font: font, color: .red)
    let digitTwo = ZoneTextStyle(font: font, color: .blue)
    let plainUnmatched = ZoneTextLayout.typeset(
      ZoneStyledText([
        ("שלום ", plain),
        ("1", digitOne),
        ("\u{2069}", plain),
        ("2", digitTwo),
      ]),
      width: 500
    ).lines
    XCTAssertTrue(
      try isReversed(in: plainUnmatched, first: 1, second: 3),
      "コード外の対にならない PDI は中立文字のまま残る")
  }

  func testParagraphDirectionFollowsUAX9P2AcrossDeepIsolatesSeparatorsAndSurrogates() throws {
    let plain = ZoneTextStyle(font: font, color: .white)
    let cases = [
      DirectionCase(
        name: "200段の isolate 内の RTL を飛ばす",
        source: String(repeating: "\u{2067}", count: 200)
          + String(repeating: "\u{2069}", count: 125) + "שלום"
          + String(repeating: "\u{2069}", count: 75) + " word",
        rightToLeft: false),
      DirectionCase(
        name: "200段の isolate 内の LTR を飛ばす",
        source: String(repeating: "\u{2066}", count: 200)
          + String(repeating: "\u{2069}", count: 125) + "word"
          + String(repeating: "\u{2069}", count: 75) + " שלום",
        rightToLeft: true),
      DirectionCase(
        name: "125段の LRE 後の 126段目 isolate 内の RTL を飛ばす",
        source: String(repeating: "\u{202A}", count: 125) + "\u{2066}שלום\u{2069} word",
        rightToLeft: false),
      DirectionCase(
        name: "未閉じ isolate の後の段落区切りで向き判定を初期化する",
        source: "\u{2066}word\u{2029}שלום",
        rightToLeft: true),
      DirectionCase(
        name: "4,096 境界をまたぐ補助平面 RTL 文字を分断しない",
        source: String(repeating: "1 ", count: 2_047) + "1\u{10800}",
        rightToLeft: true),
    ]
    for item in cases {
      let first = try XCTUnwrap(
        ZoneTextLayout.typeset(ZoneStyledText([(item.source, plain)]), width: 300).lines.first)
      XCTAssertEqual(
        first.x(of: first.range.location) > first.width / 2, item.rightToLeft, item.name)
    }

    let rtlPair: [UInt16] = [0xD802, 0xDC00]
    XCTAssertTrue(ZoneComposition.isRightToLeft(rtlPair, 0..<rtlPair.count), "前提: U+10800 は右から左")
    let splitByControl: [UInt16] = [0xD802, 0x202A, 0xDC00]
    XCTAssertFalse(
      ZoneComposition.isRightToLeft(splitByControl, 0..<splitByControl.count),
      "スキップされた制御文字の前後で単独サロゲート同士が合体しない")
    let splitByIsolate: [UInt16] = [0xD802, 0x2066, 0x0061, 0x2069, 0xDC00]
    XCTAssertFalse(
      ZoneComposition.isRightToLeft(splitByIsolate, 0..<splitByIsolate.count),
      "isolate 区間の前後で単独サロゲート同士が合体しない")
    let splitAtLimit = [UInt16](repeating: 0x31, count: 4_095) + splitByControl
    XCTAssertFalse(
      ZoneComposition.isRightToLeft(splitAtLimit, 0..<splitAtLimit.count),
      "4,096 境界直前の単独サロゲートもスキップ後の単独サロゲートと合体しない")
  }

  private func alternatingEmbeddings(_ depth: Int) -> String {
    (0..<depth).map { $0.isMultiple(of: 2) ? "\u{202B}" : "\u{202A}" }.joined()
  }

  private func assertSingleOrder(prefix: String) throws -> Bool {
    let plain = ZoneTextStyle(font: font, color: .white)
    let first = ZoneTextStyle(font: font, color: .red)
    let second = ZoneTextStyle(font: font, color: .blue)
    let lines = ZoneTextLayout.typeset(
      ZoneStyledText([(prefix, plain), ("aaa", first), ("bbb", second)]),
      width: 500
    ).lines
    return try isReversed(in: lines, first: 1, second: 2)
  }

  private func assertOrderPair(prefix: String, middle: String) throws -> (
    firstReversed: Bool, secondReversed: Bool
  ) {
    let plain = ZoneTextStyle(font: font, color: .white)
    let s1 = ZoneTextStyle(font: font, color: .red)
    let s2 = ZoneTextStyle(font: font, color: .blue)
    let s3 = ZoneTextStyle(font: font, color: .green)
    let s4 = ZoneTextStyle(font: font, color: .yellow)
    let lines = ZoneTextLayout.typeset(
      ZoneStyledText([
        (prefix, plain),
        ("aaa", s1),
        ("bbb", s2),
        (middle + " ", plain),
        ("ccc", s3),
        ("ddd", s4),
      ]),
      width: 500
    ).lines
    return (
      try isReversed(in: lines, first: 1, second: 2),
      try isReversed(in: lines, first: 4, second: 5)
    )
  }

  private func isReversed(in lines: [ZoneTextLayout.TypesetLine], first: Int, second: Int) throws
    -> Bool
  {
    let line = try XCTUnwrap(
      lines.first { !$0.spans(of: first).isEmpty && !$0.spans(of: second).isEmpty },
      "前提: 比較する 2 つの語が同じ行にある")
    let a = try XCTUnwrap(line.spans(of: first).first)
    let b = try XCTUnwrap(line.spans(of: second).first)
    return a.lowerBound > b.lowerBound
  }

  private func lineSnapshots(_ typeset: ZoneTypeset) -> [String] {
    typeset.lines.map { "\($0.range) \($0.width) \($0.runs.map(\.xs))" }
  }
}

private struct OverflowPair {
  let label: String
  let opener: String
  let closer: String
}

private struct DirectionCase {
  let name: String
  let source: String
  let rightToLeft: Bool
}
