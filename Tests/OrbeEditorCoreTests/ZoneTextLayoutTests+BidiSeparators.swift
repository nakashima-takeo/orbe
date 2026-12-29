import AppKit
import XCTest

@testable import OrbeEditorCore

extension ZoneTextLayoutTests {
  func testInlineCodeParagraphSeparatorsPreserveIsolationAndOuterControls() throws {
    let base124 = alternatingEmbeddings(124)
    let plain = plainStyle(.white)
    let code = ZoneTextStyle(font: mono, color: .red, padding: padding)
    for (name, separator) in [
      ("U+001C", "\u{001C}"), ("CR", "\r"), ("NEL", "\u{0085}"), ("PS", "\u{2029}"),
    ] {
      let parts = ["abc ", "x\(separator)عربي", "123", " def"]
      XCTAssertEqual(check(parts, code: 1, width: 500), [], "\(name): コード内段落区切りで隔離と背景が壊れない")
      let lines = ZoneTextLayout.typeset(styled(parts, padding: padding), width: 500).lines
      let tailLine = try XCTUnwrap(lines.last)
      XCTAssertLessThanOrEqual(
        try XCTUnwrap(tailLine.spans(of: 1).first).upperBound,
        try XCTUnwrap(tailLine.spans(of: 2).first).lowerBound + 0.01,
        "\(name): コード外の数字がコード内へ割り込まない")
      let start = parts[0].utf16.count
      let end = start + parts[1].utf16.count
      for line in lines {
        guard let ground = line.spans(of: 1).first else { continue }
        if NSLocationInRange(start, line.range) {
          XCTAssertEqual(line.offset(atX: ground.lowerBound + 1), start, "\(name): 先頭余白の当たり")
        }
        if line.range.location < end && end <= NSMaxRange(line.range) {
          XCTAssertEqual(line.offset(atX: ground.upperBound - 1), end, "\(name): 末尾余白の当たり")
        }
      }

      let acrossWindows = ZoneStyledText([
        ("\u{202E}", plain), ("x\(separator)y", code),
        (String(repeating: "word ", count: 1_000), plain),
        ("aaa", plainStyle(.red)), ("bbb", plainStyle(.blue)),
      ])
      let windowed = ZoneTextLayout.typeset(acrossWindows, width: 300)
      let whole = ZoneTextLayout.typeset(acrossWindows, width: 300, window: 1 << 20)
      XCTAssertEqual(lineSnapshots(windowed), lineSnapshots(whole), "\(name): 窓分割と全文一括が一致する")
      XCTAssertTrue(
        try isReversed(in: windowed.lines, first: 3, second: 4),
        "\(name): コード内の段落区切りは外側の RLO を初期化しない")

      let sameWindow = ZoneStyledText([
        (base124 + "\u{202E}" + String(repeating: "\u{202D}", count: 5), plain),
        ("x\(separator)y", code), ("\u{202C}", plain),
        ("aaa", plainStyle(.red)), ("bbb", plainStyle(.blue)),
      ])
      XCTAssertTrue(
        try isReversed(
          in: ZoneTextLayout.typeset(sameWindow, width: 300).lines, first: 3, second: 4),
        "\(name): コード内の段落区切りで外側の満タン状態が初期化されない")
    }

    XCTAssertEqual(
      check(["abc ", "\u{2067}\u{2067}x\u{001C}y", " def ghi."], code: 1, width: 500), [],
      "コード内の段落区切りで内側の未閉じ制御字の追跡が初期化されない")
  }

  func testInlineCodeLineBreakingParagraphSeparatorsPreserveLineMetricsAndSelection() throws {
    for (name, separator) in [("CR", "\r"), ("NEL", "\u{0085}"), ("PS", "\u{2029}")] {
      let reversedSpaced = ["abc ", "عربي \(separator)y", " def"]
      let reversedTight = ["abc ", "عربي\(separator)y", " def"]
      XCTAssertEqual(
        check(reversedSpaced, code: 1, width: 500), [], "\(name): 逆向きコードの行末空白で背景が壊れない")
      let spacedLines = ZoneTextLayout.typeset(
        styled(reversedSpaced, padding: padding), width: 500
      ).lines
      let tightLines = ZoneTextLayout.typeset(
        styled(reversedTight, padding: padding), width: 500
      ).lines
      XCTAssertEqual(spacedLines.count, 2, "\(name): 強制改行で 2 行に分かれる")
      XCTAssertEqual(
        spacedLines[0].width, tightLines[0].width, accuracy: 0.01,
        "\(name): 逆向きコードの行末空白が行幅に算入されない")
      XCTAssertLessThanOrEqual(
        try XCTUnwrap(spacedLines[0].spans(of: 1).first).upperBound, spacedLines[0].width + 0.01,
        "\(name): 逆向きコードの行末空白で地が行幅をはみ出さない")

      let narrowParts = ["abc ", "عربي          \(separator)y", " def"]
      XCTAssertEqual(check(narrowParts, code: 1, width: 80), [], "\(name): 狭幅の逆向きコード行末空白")
      let narrowLines = ZoneTextLayout.typeset(
        styled(narrowParts, padding: padding), width: 80
      ).lines
      XCTAssertEqual(narrowLines.count, 2, "\(name): 狭幅でも行末空白の連続で単語が分断されない")
      XCTAssertEqual(
        narrowLines[0].range,
        NSRange(location: 0, length: "abc عربي          \(separator)".utf16.count),
        "\(name): 1 行目が強制改行まで 1 行に収まる")

      let combiningParts = ["abc ", "x\(separator)\u{0301}", " def"]
      XCTAssertEqual(
        check(combiningParts, code: 1, width: 500), [], "\(name): 強制改行またぎ結合記号で背景が壊れない")
      let combiningLines = ZoneTextLayout.typeset(
        styled(combiningParts, padding: padding), width: 500
      ).lines
      XCTAssertEqual(combiningLines.count, 2, "\(name): 結合記号の前の強制改行で 2 行に分かれる")
      XCTAssertGreaterThanOrEqual(
        try XCTUnwrap(combiningLines[1].spans(of: 1).first).lowerBound, 0,
        "\(name): 次行の結合記号が負の x 座標へはみ出さない")

      let caretLines = ZoneTextLayout.typeset(
        styled(["abc ", "x\(separator)y", " def"], padding: padding), width: 500
      ).lines
      XCTAssertEqual(caretLines.count, 2, "\(name): キャレット検証の強制改行で 2 行に分かれる")
      XCTAssertGreaterThan(caretLines[0].x(of: 4), 0, "\(name): コード先頭のキャレットが正の位置にある")
      XCTAssertGreaterThan(
        caretLines[0].x(of: 5), caretLines[0].x(of: 4),
        "\(name): 強制改行直前のキャレットが 0 に落ちず字の後ろにある")
    }

    let spacedLine = try XCTUnwrap(
      ZoneTextLayout.typeset(styled(["abc ", "x \ry", " def"], padding: padding), width: 500)
        .lines.first)
    XCTAssertLessThanOrEqual(
      try XCTUnwrap(spacedLine.spans(of: 1).first).upperBound, spacedLine.width + 0.01,
      "CR 直前の行末空白でコードの地が行幅をはみ出さない")
  }

  func testInlineCodeOverflowIsolateMatchesWindowedDirection() throws {
    let plain = plainStyle(.white)
    let code = ZoneTextStyle(font: mono, color: .red, padding: padding)
    let lre125 = String(repeating: "\u{202A}", count: 125)
    let pdf125 = String(repeating: "\u{202C}", count: 125)

    for (name, inner, tail, rightToLeft) in [
      ("126段目 isolate 内 RTL を飛ばし LTR にする", "שלום", "word ", false),
      ("126段目 isolate 内 LTR を飛ばし RTL にする", "word", "שלום ", true),
      ("126段目 isolate 内 Type B 後の RTL を飛ばし LTR にする", "word\u{001C}שלום", "abc ", false),
      ("126段目 isolate 内 Type B 後の LTR を飛ばし RTL にする", "שלום\u{001C}word", "שלום ", true),
    ] {
      let body = lre125 + "\u{2066}\(inner)\u{2069}" + pdf125 + " " + tail
      let single = ZoneStyledText([("abc ", plain), (body, code), (" def", plain)])
      let singleLine = try XCTUnwrap(ZoneTextLayout.typeset(single, width: 500).lines.first)
      let firstOffset = ("abc " + lre125 + "\u{2066}").utf16.count
      let tailOffset = ("abc " + lre125 + "\u{2066}\(inner)\u{2069}" + pdf125 + " ").utf16.count
      XCTAssertEqual(
        singleLine.x(of: firstOffset) > singleLine.x(of: tailOffset), rightToLeft,
        "\(name): 1 窓組版の向きが P2 Note 3 と一致する")

      let longBody = body + String(repeating: tail, count: 1_000)
      let longText = ZoneStyledText([("abc ", plain), (longBody, code), (" def", plain)])
      let windowed = ZoneTextLayout.typeset(longText, width: 300)
      let whole = ZoneTextLayout.typeset(longText, width: 300, window: 1 << 20)
      XCTAssertEqual(
        codeLineSnapshots(windowed), codeLineSnapshots(whole),
        "\(name): 1 窓組版と窓分割組版の向き・余白位置が一致する")
    }
  }

  func testInlineCodeParagraphSeparatorsKeepIsolateDirectionAcrossWindowsAndOverflow() throws {
    let plain = plainStyle(.white)
    let code = ZoneTextStyle(font: mono, color: .red, padding: padding)
    let filler = String(repeating: " 2", count: 2_500)
    for (name, separator) in [
      ("U+001C", "\u{001C}"), ("CR", "\r"), ("NEL", "\u{0085}"), ("PS", "\u{2029}"),
    ] {
      let ltrBody = "1 \u{2066}word\(separator)שלום" + filler
      let ltrText = ZoneStyledText([("abc ", plain), (ltrBody, code), (" def", plain)])
      XCTAssertEqual(
        codeLineSnapshots(ZoneTextLayout.typeset(ltrText, width: 300)),
        codeLineSnapshots(ZoneTextLayout.typeset(ltrText, width: 300, window: 1 << 20)),
        "\(name): isolate 内 Type B 後 RTL の 1 窓と窓分割が一致する")

      let rtlBody = "\u{2066}שלום\(separator)word\u{2069} שלום" + filler
      let rtlText = ZoneStyledText([("abc ", plain), (rtlBody, code), (" def", plain)])
      XCTAssertEqual(
        codeLineSnapshots(ZoneTextLayout.typeset(rtlText, width: 300)),
        codeLineSnapshots(ZoneTextLayout.typeset(rtlText, width: 300, window: 1 << 20)),
        "\(name): 閉じた isolate 内 Type B 後 LTR の 1 窓と窓分割が一致する")
    }

    let overflowBody =
      "1 \u{2066}" + String(repeating: "\u{202A}", count: 124) + "\u{2066}a\u{2069}\u{001C}שלום"
    let baseBody = "1 \u{2066}a\u{001C}שלום"
    let overflowLine = try XCTUnwrap(
      ZoneTextLayout.typeset(
        ZoneStyledText([("abc ", plain), (overflowBody, code), (" def", plain)]), width: 500
      ).lines.first)
    let baseLine = try XCTUnwrap(
      ZoneTextLayout.typeset(
        ZoneStyledText([("abc ", plain), (baseBody, code), (" def", plain)]), width: 500
      ).lines.first)
    let overflowOne = "abc ".utf16.count
    let overflowHebrew = ("abc " + overflowBody).utf16.count - "שלום".utf16.count
    let baseHebrew = ("abc " + baseBody).utf16.count - "שלום".utf16.count
    XCTAssertEqual(
      overflowLine.x(of: overflowOne) > overflowLine.x(of: overflowHebrew),
      baseLine.x(of: overflowOne) > baseLine.x(of: baseHebrew),
      "126 段超過 isolate と Type B が重なっても 1 窓内のコード向きが反転しない")
    XCTAssertLessThan(
      overflowLine.x(of: overflowOne), overflowLine.x(of: overflowHebrew),
      "未閉じ isolate 内の Type B 後 RTL は LTR として並ぶ")
  }
}
