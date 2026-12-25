import XCTest

@testable import Orbe

final class L10nCompletenessTests: OrbeTestCase {
  func testEveryKeyHasNonEmptyJapaneseAndEnglish() {
    for key in L10nKey.allCases {
      guard let entry = L10n.table[key] else {
        XCTFail("L10n.table に \(key) が無い")
        continue
      }
      XCTAssertFalse(
        entry.ja.trimmingCharacters(in: .whitespaces).isEmpty, "\(key) の ja が空")
      XCTAssertFalse(
        entry.en.trimmingCharacters(in: .whitespaces).isEmpty, "\(key) の en が空")
    }
  }

  func testEveryKeyHasMatchingFormatSpecifiersAcrossLanguages() {
    for key in L10nKey.allCases {
      guard L10n.table[key] != nil else {
        XCTFail("L10n.table に \(key) が無い")
        continue
      }
      let entries = Language.allCases.map { (language: $0, template: L10n.string(key, $0)) }
      for failure in FormatSpecifierValidator.validate(entries) {
        XCTFail("\(key): \(failure)")
      }
    }
  }

  func testFormatSpecifierValidatorAcceptsValidAndRejectsInvalidCases() {
    struct Case {
      let label: String
      let ja: String
      let en: String
    }

    let validCases: [Case] = [
      Case(label: "位置指定の語順入替", ja: "%1$@ の %2$lld 行を破棄", en: "Discard %2$lld lines in %1$@"),
      Case(label: "位置指定の重複参照", ja: "%1$@ と %2$@ (%1$@)", en: "%2$@ and %1$@ (%1$@)"),
      Case(label: "エスケープ %%", ja: "%lld%% 到達", en: "At %lld%%"),
      Case(label: "素文言のリテラル %", ja: "100%（上限のみ）", en: "100% (limit only)"),
      Case(label: "動的幅 *", ja: "%*d", en: "%*d"),
      Case(label: "位置指定の動的幅", ja: "%2$*1$@", en: "%1$d %2$@"),
      Case(label: "同値な指定子", ja: "%d %lld %.1f", en: "%i %qd %05.2lf"),
    ]
    for c in validCases {
      let failures = FormatSpecifierValidator.validate([(.ja, c.ja), (.en, c.en)])
      XCTAssertTrue(failures.isEmpty, "\(c.label) を誤って拒否した: \(failures)")
    }

    let invalidCases: [Case] = [
      Case(label: "個数不足", ja: "%@を隠す", en: "Hide"),
      Case(label: "個数過剰", ja: "%@を隠す", en: "Hide %@ %@"),
      Case(label: "型不一致", ja: "%@ 件", en: "%lld items"),
      Case(label: "変換種別不一致 (%u vs %x)", ja: "%u", en: "%x"),
      Case(label: "変換種別不一致 (%f vs %e)", ja: "%f", en: "%e"),
      Case(label: "長さ修飾子不一致 (%d vs %lld)", ja: "%d", en: "%lld"),
      Case(label: "長さ修飾子不一致 (%ld vs %lld)", ja: "%ld", en: "%lld"),
      Case(label: "文字型不一致 (%lc vs %C)", ja: "%lc", en: "%C"),
      Case(label: "文字列型不一致 (%ls vs %S)", ja: "%ls", en: "%S"),
      Case(label: "位置指定の型入替", ja: "%1$@ の %2$lld 行", en: "%1$lld lines in %2$@"),
      Case(label: "位置指定の欠番", ja: "%1$@ %2$@", en: "%1$@ %3$@"),
      Case(label: "位置指定と非位置指定の混在", ja: "%1$@ %2$@", en: "%1$@ %@"),
      Case(label: "位置指定 0$", ja: "%1$@", en: "%0$@"),
      Case(label: "同一位置の型矛盾", ja: "%1$@ %2$lld", en: "%1$@ %1$lld %2$lld"),
      Case(label: "未エスケープ %", ja: "%lld%% 到達", en: "At %lld%"),
      Case(label: "%% と未エスケープ %", ja: "100%%", en: "100%"),
      Case(label: "動的幅の欠落", ja: "%*d", en: "%d"),
      Case(label: "Foundation 非対応の ' フラグ (片側)", ja: "%d", en: "%'d"),
      Case(label: "Foundation 非対応の ' フラグ (両側)", ja: "%'d %@", en: "%'d %@"),
    ]
    for c in invalidCases {
      let failures = FormatSpecifierValidator.validate([(.ja, c.ja), (.en, c.en)])
      XCTAssertFalse(failures.isEmpty, "\(c.label) を検知できなかった")
    }
  }
}

private enum FormatLength: String {
  case hh, h, l, ll
  case bigL = "L"
  case z, t, j
}

private enum FormatArgumentKind: String {
  case object = "@"
  case signedDecimal = "d"
  case unsignedDecimal = "u"
  case octal = "o"
  case hex = "x"
  case floatFixed = "f"
  case floatScientific = "e"
  case floatGeneral = "g"
  case floatHex = "a"
  case char = "c"
  case unichar = "C"
  case cString = "s"
  case wideString = "S"
  case pointer = "p"
}

private struct FormatArgument: Equatable, CustomStringConvertible {
  let kind: FormatArgumentKind
  let length: FormatLength?

  var description: String {
    "%\(length?.rawValue ?? "")\(kind.rawValue)"
  }
}

private struct FormatToken {
  let position: Int?
  let type: FormatArgument
}

private struct FormatScan {
  var tokens: [FormatToken] = []
  var hasEscapedPercent = false
  var malformedPercents: [String] = []
}

private struct FormatSpecError: Error, CustomStringConvertible {
  let description: String
}

private enum FormatSpecifierValidator {
  static func validate(_ entries: [(language: Language, template: String)]) -> [String] {
    let scans = entries.map { (language: $0.language, scan: scanFormat($0.template)) }
    guard scans.contains(where: { !$0.scan.tokens.isEmpty || $0.scan.hasEscapedPercent }) else {
      return []
    }
    var failures: [String] = []
    var resolved: [(language: Language, types: [FormatArgument])] = []
    for item in scans {
      do {
        resolved.append((item.language, try resolveArguments(item.scan)))
      } catch {
        failures.append("\(item.language) の書式指定子が不正: \(error)")
      }
    }
    guard resolved.count == scans.count, let base = resolved.first else { return failures }
    for item in resolved.dropFirst() where item.types != base.types {
      failures.append(
        "書式指定子が \(base.language) (\(base.types)) と \(item.language) (\(item.types)) で一致しない")
    }
    return failures
  }

  private static func scanFormat(_ template: String) -> FormatScan {
    var result = FormatScan()
    var cursor = template.startIndex
    while cursor < template.endIndex {
      guard template[cursor] == "%" else {
        cursor = template.index(after: cursor)
        continue
      }
      let afterPercent = template.index(after: cursor)
      if afterPercent < template.endIndex && template[afterPercent] == "%" {
        result.hasEscapedPercent = true
        cursor = template.index(after: afterPercent)
        continue
      }
      if let parsed = parseSpecifier(in: template, afterPercent: afterPercent) {
        result.tokens.append(contentsOf: parsed.tokens)
        cursor = parsed.end
      } else {
        let sampleEnd =
          template.index(cursor, offsetBy: 8, limitedBy: template.endIndex) ?? template.endIndex
        result.malformedPercents.append(String(template[cursor..<sampleEnd]))
        cursor = afterPercent
      }
    }
    return result
  }

  private static func parseSpecifier(
    in s: String, afterPercent start: String.Index
  ) -> (tokens: [FormatToken], end: String.Index)? {
    var cursor = start
    let valuePosition = consumePositionalIndex(in: s, from: &cursor)
    consumeFlags(in: s, from: &cursor)
    var tokens: [FormatToken] = []
    if let widthToken = consumeWidth(in: s, from: &cursor) {
      tokens.append(widthToken)
    }
    if let precisionToken = consumePrecision(in: s, from: &cursor) {
      tokens.append(precisionToken)
    }
    let length = consumeLengthModifier(in: s, from: &cursor)
    guard cursor < s.endIndex,
      let valueType = argumentType(conversion: s[cursor], length: length)
    else {
      return nil
    }
    tokens.append(FormatToken(position: valuePosition, type: valueType))
    return (tokens, s.index(after: cursor))
  }

  private static func consumePositionalIndex(in s: String, from cursor: inout String.Index) -> Int?
  {
    var probe = cursor
    while probe < s.endIndex && s[probe].isASCII && s[probe].isNumber {
      probe = s.index(after: probe)
    }
    guard probe > cursor && probe < s.endIndex && s[probe] == "$" else { return nil }
    let index = Int(s[cursor..<probe]) ?? 0
    cursor = s.index(after: probe)
    return index
  }

  private static func consumeFlags(in s: String, from cursor: inout String.Index) {
    while cursor < s.endIndex && "-+ #0".contains(s[cursor]) {
      cursor = s.index(after: cursor)
    }
  }

  private static func consumeDynamicInt(
    in s: String, from cursor: inout String.Index
  ) -> FormatToken? {
    guard cursor < s.endIndex && s[cursor] == "*" else { return nil }
    cursor = s.index(after: cursor)
    return FormatToken(
      position: consumePositionalIndex(in: s, from: &cursor),
      type: FormatArgument(kind: .signedDecimal, length: nil))
  }

  private static func consumeWidth(in s: String, from cursor: inout String.Index) -> FormatToken? {
    if let dynamic = consumeDynamicInt(in: s, from: &cursor) { return dynamic }
    consumeDigits(in: s, from: &cursor)
    return nil
  }

  private static func consumePrecision(
    in s: String, from cursor: inout String.Index
  ) -> FormatToken? {
    guard cursor < s.endIndex && s[cursor] == "." else { return nil }
    cursor = s.index(after: cursor)
    if let dynamic = consumeDynamicInt(in: s, from: &cursor) { return dynamic }
    consumeDigits(in: s, from: &cursor)
    return nil
  }

  private static func consumeDigits(in s: String, from cursor: inout String.Index) {
    while cursor < s.endIndex && s[cursor].isASCII && s[cursor].isNumber {
      cursor = s.index(after: cursor)
    }
  }

  private static func consumeLengthModifier(
    in s: String, from cursor: inout String.Index
  ) -> FormatLength? {
    guard cursor < s.endIndex else { return nil }
    let next = s.index(after: cursor)
    if next < s.endIndex {
      switch (s[cursor], s[next]) {
      case ("h", "h"):
        cursor = s.index(after: next)
        return .hh
      case ("l", "l"):
        cursor = s.index(after: next)
        return .ll
      default:
        break
      }
    }
    let single: FormatLength? =
      switch s[cursor] {
      case "h": .h
      case "l": .l
      case "L": .bigL
      case "q": .ll
      case "z": .z
      case "t": .t
      case "j": .j
      default: nil
      }
    if single != nil {
      cursor = next
    }
    return single
  }

  private static func integerKind(for conversion: Character) -> FormatArgumentKind? {
    switch conversion {
    case "d", "i": .signedDecimal
    case "u": .unsignedDecimal
    case "o": .octal
    case "x", "X": .hex
    default: nil
    }
  }

  private static func floatKind(for conversion: Character) -> FormatArgumentKind? {
    switch conversion {
    case "f", "F": .floatFixed
    case "e", "E": .floatScientific
    case "g", "G": .floatGeneral
    case "a", "A": .floatHex
    default: nil
    }
  }

  private static func argumentType(
    conversion: Character, length: FormatLength?
  ) -> FormatArgument? {
    if let kind = integerKind(for: conversion), length != .bigL {
      return FormatArgument(kind: kind, length: length)
    }
    if let kind = floatKind(for: conversion) {
      switch length {
      case nil, .l: return FormatArgument(kind: kind, length: nil)
      case .bigL: return FormatArgument(kind: kind, length: .bigL)
      default: return nil
      }
    }
    switch (conversion, length) {
    case ("@", nil): return FormatArgument(kind: .object, length: nil)
    case ("D", nil): return FormatArgument(kind: .signedDecimal, length: nil)
    case ("U", nil): return FormatArgument(kind: .unsignedDecimal, length: nil)
    case ("O", nil): return FormatArgument(kind: .octal, length: nil)
    case ("c", nil), ("c", .l): return FormatArgument(kind: .char, length: length)
    case ("C", nil): return FormatArgument(kind: .unichar, length: nil)
    case ("s", nil), ("s", .l): return FormatArgument(kind: .cString, length: length)
    case ("S", nil): return FormatArgument(kind: .wideString, length: nil)
    case ("p", nil): return FormatArgument(kind: .pointer, length: nil)
    default: return nil
    }
  }

  private static func resolveArguments(_ scan: FormatScan) throws -> [FormatArgument] {
    if !scan.malformedPercents.isEmpty {
      throw FormatSpecError(description: "未エスケープの %: \(scan.malformedPercents)")
    }
    guard !scan.tokens.isEmpty else { return [] }
    let hasPositional = scan.tokens.contains { $0.position != nil }
    let hasNonPositional = scan.tokens.contains { $0.position == nil }
    if hasPositional && hasNonPositional {
      throw FormatSpecError(description: "位置指定子と非位置指定子が混在している")
    }
    if !hasPositional {
      return scan.tokens.map(\.type)
    }
    return try resolvePositionalArguments(scan.tokens)
  }

  private static func resolvePositionalArguments(
    _ tokens: [FormatToken]
  ) throws -> [FormatArgument] {
    var byPosition: [Int: FormatArgument] = [:]
    var maxPosition = 0
    for token in tokens {
      let pos = token.position ?? 0
      if pos < 1 {
        throw FormatSpecError(description: "位置 \(pos)$ が 1 未満")
      }
      if let existing = byPosition[pos], existing != token.type {
        throw FormatSpecError(
          description: "位置 \(pos)$ の型が矛盾 (\(existing) vs \(token.type))")
      }
      byPosition[pos] = token.type
      maxPosition = max(maxPosition, pos)
    }
    if maxPosition > byPosition.count {
      let missing = (1...(byPosition.count + 1)).first { byPosition[$0] == nil } ?? 1
      throw FormatSpecError(description: "位置 \(missing)$ が欠番")
    }
    return (1...maxPosition).map { byPosition[$0]! }
  }
}
