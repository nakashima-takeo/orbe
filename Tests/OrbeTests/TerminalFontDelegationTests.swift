import CoreText
import XCTest

@testable import Orbe

final class TerminalFontDelegationTests: OrbeTestCase {

  private let circledOne: UInt32 = 0x2460

  private let hiraganaA: UInt32 = 0x3042

  private let referenceSize: CGFloat = 12

  private let symbolBlocks: [ClosedRange<UInt32>] = [
    0x2190...0x21FF,
    0x2460...0x24FF,
    0x2600...0x26FF,
    0x2700...0x27BF,
    0xE000...0xF8FF,
    0x1F100...0x1F1FF,
    0x1F300...0x1F5FF,
    0x1F600...0x1F64F,
    0x1F680...0x1F6FF,
    0xF0000...0xFFFFD,
    0x100000...0x10FFFD,
  ]

  func testEveryCodepointMapLineIsParsed() {
    let declared = text("app/orbe-defaults.conf").split(separator: "\n")
      .filter { $0.hasPrefix("font-codepoint-map") }
    XCTAssertFalse(declared.isEmpty, "app/orbe-defaults.conf に font-codepoint-map 行が無い")
    XCTAssertEqual(
      codepointMapLines().count, declared.count,
      "font-codepoint-map 行にパースできない表記がある（下流の検証が静かに空振りする）")
  }

  func testSymbolDelegationStaysWithinSymbolBlocks() throws {
    _ = try symbolDelegationLine()
    let symbolLines = codepointMapLines().filter { !$0.covers(hiraganaA) }
    XCTAssertFalse(symbolLines.isEmpty, "記号委譲行が 1 本も無い")
    let offenders = symbolLines.flatMap { line in
      line.ranges.flatMap { Array($0) }
        .filter { codepoint in !symbolBlocks.contains { $0.contains(codepoint) } }
        .map { "\(describe($0)) → \(line.family)" }
    }
    XCTAssertTrue(
      offenders.isEmpty,
      "isSymbol ブロックの外へ委譲している"
        + "（.fit が働かず全角字形が隣セルへはみ出す）: \(offenders)")
  }

  func testDelegationCoversTheGlyphsItWasIntroducedFor() throws {
    let line = try symbolDelegationLine()
    let font = try delegateFont(family: line.family)
    let representatives: [UInt32] = [
      0x2460, 0x2473, 0x24B6, 0x24D0, 0x24EA, 0x2605, 0x2606, 0x266A, 0x266B, 0x2776,
    ]
    let dropped = representatives.filter { codepoint in
      !line.covers(codepoint) || glyph(for: codepoint, in: font) == nil
    }
    XCTAssertTrue(
      dropped.isEmpty,
      "委譲レンジから外れているか `\(line.family)` にグリフが無い: \(dropped.map(describe))")
  }

  func testRegisteredFontsMatchBundleCopies() {
    XCTAssertEqual(
      Set(TerminalFonts.bundledResources), fontsCopiedIntoBundle(),
      "TerminalFonts.bundledResources と build-app.sh のコピー集合がずれている"
        + "（登録漏れ＝名前解決に失敗／同梱漏れ＝ファイルが無い。どちらも実行時は無警告）")
  }

  func testBundledFontsAreAttributedInNotice() {
    let copied = fontsCopiedIntoBundle()
    XCTAssertFalse(copied.isEmpty, "scripts/build-app.sh から同梱 TTF を 1 つも取れていない")
    let missing = copied.subtracting(attributedFontFileNames()).sorted()
    XCTAssertTrue(missing.isEmpty, "NOTICE に帰属の無い同梱フォント: \(missing)")
  }

  func testLayerOneCodepointMapsExcludeEmojiBases() {
    let offenders = codepointMapLines().flatMap { line in
      line.ranges.flatMap { Array($0) }
        .filter { UnicodeScalar($0)?.properties.isEmoji == true }
        .map { "\(describe($0)) → \(line.family)" }
    }
    XCTAssertTrue(
      offenders.isEmpty,
      "絵文字ベースの codepoint を層1 の font-codepoint-map が捕まえている"
        + "（VS16 付きが置換文字になる）: \(offenders)")
  }

  func testBundledJuliaMonoIsNotAColorFont() throws {
    let url = repoRoot().appendingPathComponent("app/JuliaMono-Regular.ttf")
    let descriptors = try XCTUnwrap(
      CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
      "app/JuliaMono-Regular.ttf を読めない")
    let descriptor = try XCTUnwrap(descriptors.first, "app/JuliaMono-Regular.ttf に face が無い")
    let font = CTFontCreateWithFontDescriptor(descriptor, referenceSize, nil)
    XCTAssertEqual(
      CTFontCopyFamilyName(font) as String, "JuliaMono",
      "同梱 TTF のファミリ名が JuliaMono でない（discovery の受け皿として機能しない）")
    XCTAssertFalse(
      CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs),
      "同梱 JuliaMono がカラーフォント判定される"
        + "（SVG テーブル入りの版。discovery が text 用途で拒否し、登録が無言で無効化する）")
  }

  private struct CodepointMapLine {
    let ranges: [ClosedRange<UInt32>]
    let family: String

    func covers(_ codepoint: UInt32) -> Bool { ranges.contains { $0.contains(codepoint) } }
  }

  private func codepointMapLines() -> [CodepointMapLine] {
    let key = "font-codepoint-map = "
    return text("app/orbe-defaults.conf").split(separator: "\n").compactMap { line in
      guard line.hasPrefix(key) else { return nil }
      let value = line.dropFirst(key.count)
      guard let separator = value.lastIndex(of: "=") else { return nil }
      let tokens = value[..<separator].split(separator: ",")
      let ranges = tokens.compactMap(parseRange)
      let family = value[value.index(after: separator)...].trimmingCharacters(in: .whitespaces)
      guard ranges.count == tokens.count, !ranges.isEmpty, !family.isEmpty else { return nil }
      return CodepointMapLine(ranges: ranges, family: family)
    }
  }

  private func parseRange(_ token: Substring) -> ClosedRange<UInt32>? {
    let ends = token.split(separator: "-").map { $0.trimmingCharacters(in: .whitespaces) }
    let values = ends.compactMap { $0.hasPrefix("U+") ? UInt32($0.dropFirst(2), radix: 16) : nil }
    guard values.count == ends.count, let low = values.first, let high = values.last, low <= high
    else { return nil }
    return low...high
  }

  private func symbolDelegationLine() throws -> CodepointMapLine {
    try XCTUnwrap(
      codepointMapLines().last { $0.covers(circledOne) },
      "app/orbe-defaults.conf に \(describe(circledOne)) を委譲する font-codepoint-map 行が無い")
  }

  private func matchingDescriptors(family: String) -> [CTFontDescriptor] {
    let descriptor = CTFontDescriptorCreateWithAttributes(
      [kCTFontFamilyNameAttribute: family] as CFDictionary)
    let collection = CTFontCollectionCreateWithFontDescriptors([descriptor] as CFArray, nil)
    return CTFontCollectionCreateMatchingFontDescriptors(collection) as? [CTFontDescriptor] ?? []
  }

  private func delegateFont(family: String) throws -> CTFont {
    let descriptor = try XCTUnwrap(
      matchingDescriptors(family: family).first,
      "委譲先 `\(family)` に一致するフォントがシステムに無い")
    return CTFontCreateWithFontDescriptor(descriptor, referenceSize, nil)
  }

  private func glyph(for codepoint: UInt32, in font: CTFont) -> CGGlyph? {
    guard let scalar = UnicodeScalar(codepoint) else { return nil }
    var utf16 = Array(String(scalar).utf16)
    var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
    _ = CTFontGetGlyphsForCharacters(font, &utf16, &glyphs, utf16.count)
    guard let first = glyphs.first, first != 0 else { return nil }
    return first
  }

  private func fontsCopiedIntoBundle() -> Set<String> {
    let matches = regexMatches(
      #"Contents/Resources/([A-Za-z0-9._-]+)\.ttf"#, in: text("scripts/build-app.sh"))
    return Set(matches.map { $0[1] })
  }

  private func attributedFontFileNames() -> Set<String> {
    let notice = text("NOTICE")
    var names = Set(regexMatches(#"([A-Za-z0-9._-]+)\.ttf"#, in: notice).map { $0[1] })
    for match in regexMatches(#"([A-Za-z0-9._-]*)\{([^}]*)\}([A-Za-z0-9._-]*)\.ttf"#, in: notice) {
      for style in match[2].split(separator: ",") { names.insert(match[1] + style + match[3]) }
    }
    return names
  }

  private func regexMatches(_ pattern: String, in text: String) -> [[String]] {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    let whole = NSRange(text.startIndex..., in: text)
    return regex.matches(in: text, range: whole).map { match in
      (0..<match.numberOfRanges).map { index in
        Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
      }
    }
  }

  private func text(_ relativePath: String) -> String {
    let url = repoRoot().appendingPathComponent(relativePath)
    return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
  }

  private func repoRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  }

  private func describe(_ codepoint: UInt32) -> String {
    let scalar = UnicodeScalar(codepoint).map(String.init) ?? "?"
    return String(format: "U+%04X %@", codepoint, scalar)
  }
}
