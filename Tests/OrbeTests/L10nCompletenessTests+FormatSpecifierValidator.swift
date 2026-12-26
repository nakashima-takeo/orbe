@testable import Orbe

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

private enum ResolveResult {
  case success([FormatArgument])
  case failure(L10nCompletenessTests.FormatValidationFailure)
}

extension L10nCompletenessTests {
  enum FormatValidationFailureKind: Equatable {
    case malformedPercent
    case escapedPercentWithoutSpecifier
    case mixedPositionalAndNonPositional
    case invalidPosition
    case conflictingPositionType
    case missingPosition
    case languageMismatch
  }

  struct FormatValidationFailure: Equatable, CustomStringConvertible {
    let kind: FormatValidationFailureKind
    let description: String
  }

  enum FormatSpecifierValidator {
    static func validate(
      _ entries: [(language: Language, template: String)]
    ) -> [FormatValidationFailure] {
      let scans = entries.map { (language: $0.language, scan: scanFormat($0.template)) }
      var failures: [FormatValidationFailure] = []
      var resolved: [(language: Language, types: [FormatArgument])] = []
      for item in scans {
        switch resolveArguments(item.scan, language: item.language) {
        case .success(let types):
          resolved.append((item.language, types))
        case .failure(let failure):
          failures.append(failure)
        }
      }
      guard resolved.count == scans.count, let base = resolved.first else { return failures }
      for item in resolved.dropFirst() where item.types != base.types {
        failures.append(
          FormatValidationFailure(
            kind: .languageMismatch,
            description:
              "書式指定子が \(base.language) (\(base.types)) と \(item.language) (\(item.types)) で一致しない"
          ))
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
      let hasAlternateForm = consumeFlags(in: s, from: &cursor)
      var tokens: [FormatToken] = []
      if let widthToken = consumeWidth(in: s, from: &cursor) {
        tokens.append(widthToken)
      }
      if let precisionToken = consumePrecision(in: s, from: &cursor) {
        tokens.append(precisionToken)
      }
      let length = consumeLengthModifier(in: s, from: &cursor)
      guard cursor < s.endIndex,
        let valueType = argumentType(
          conversion: s[cursor], length: length, hasAlternateForm: hasAlternateForm)
      else {
        return nil
      }
      tokens.append(FormatToken(position: valuePosition, type: valueType))
      return (tokens, s.index(after: cursor))
    }

    private static func consumePositionalIndex(
      in s: String, from cursor: inout String.Index
    ) -> Int? {
      var probe = cursor
      while probe < s.endIndex && s[probe].isASCII && s[probe].isNumber {
        probe = s.index(after: probe)
      }
      guard probe > cursor && probe < s.endIndex && s[probe] == "$" else { return nil }
      let index = Int(s[cursor..<probe]) ?? 0
      cursor = s.index(after: probe)
      return index
    }

    private static func consumeFlags(in s: String, from cursor: inout String.Index) -> Bool {
      var hasAlternateForm = false
      while cursor < s.endIndex && "-+ #0".contains(s[cursor]) {
        if s[cursor] == "#" {
          hasAlternateForm = true
        }
        cursor = s.index(after: cursor)
      }
      return hasAlternateForm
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

    private static func consumeWidth(
      in s: String, from cursor: inout String.Index
    ) -> FormatToken? {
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
      conversion: Character, length: FormatLength?, hasAlternateForm: Bool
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
      case ("@", nil) where !hasAlternateForm:
        return FormatArgument(kind: .object, length: nil)
      case ("c", nil): return FormatArgument(kind: .char, length: nil)
      case ("C", nil): return FormatArgument(kind: .unichar, length: nil)
      case ("s", nil): return FormatArgument(kind: .cString, length: nil)
      case ("S", nil): return FormatArgument(kind: .wideString, length: nil)
      case ("p", nil): return FormatArgument(kind: .pointer, length: nil)
      default: return nil
      }
    }

    private static func resolveArguments(
      _ scan: FormatScan, language: Language
    ) -> ResolveResult {
      if !scan.malformedPercents.isEmpty {
        return .failure(
          FormatValidationFailure(
            kind: .malformedPercent,
            description: "\(language) の書式指定子が不正: 未エスケープの %: \(scan.malformedPercents)"
          ))
      }
      if scan.tokens.isEmpty {
        if scan.hasEscapedPercent {
          return .failure(
            FormatValidationFailure(
              kind: .escapedPercentWithoutSpecifier,
              description: "\(language) の素文言に不要な %% が含まれる"
            ))
        }
        return .success([])
      }
      let hasPositional = scan.tokens.contains { $0.position != nil }
      let hasNonPositional = scan.tokens.contains { $0.position == nil }
      if hasPositional && hasNonPositional {
        return .failure(
          FormatValidationFailure(
            kind: .mixedPositionalAndNonPositional,
            description: "\(language) の書式指定子が不正: 位置指定子と非位置指定子が混在している"
          ))
      }
      if !hasPositional {
        return .success(scan.tokens.map(\.type))
      }
      return resolvePositionalArguments(scan.tokens, language: language)
    }

    private static func resolvePositionalArguments(
      _ tokens: [FormatToken], language: Language
    ) -> ResolveResult {
      var byPosition: [Int: FormatArgument] = [:]
      var maxPosition = 0
      for token in tokens {
        let pos = token.position ?? 0
        if pos < 1 {
          return .failure(
            FormatValidationFailure(
              kind: .invalidPosition,
              description: "\(language) の書式指定子が不正: 位置 \(pos)$ が 1 未満"
            ))
        }
        if let existing = byPosition[pos], existing != token.type {
          return .failure(
            FormatValidationFailure(
              kind: .conflictingPositionType,
              description:
                "\(language) の書式指定子が不正: 位置 \(pos)$ の型が矛盾 (\(existing) vs \(token.type))"
            ))
        }
        byPosition[pos] = token.type
        maxPosition = max(maxPosition, pos)
      }
      if maxPosition > byPosition.count {
        let missing = (1...(byPosition.count + 1)).first { byPosition[$0] == nil } ?? 1
        return .failure(
          FormatValidationFailure(
            kind: .missingPosition,
            description: "\(language) の書式指定子が不正: 位置 \(missing)$ が欠番"
          ))
      }
      return .success((1...maxPosition).map { byPosition[$0]! })
    }
  }
}
