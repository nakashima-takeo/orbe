import Foundation

extension HarnessFrontmatterParser {
  static func parseDoubleQuotedScalar(
    _ slice: Substring, lineNumber: Int
  ) throws -> (String, Substring) {
    let scalars = slice.unicodeScalars
    var index = scalars.index(after: scalars.startIndex)
    var output = String.UnicodeScalarView()

    while index < scalars.endIndex {
      let scalar = scalars[index]
      if scalar == "\"" {
        let next = scalars.index(after: index)
        let text = String(output)
        if HarnessCatalogIdentifier.containsForbiddenScalarCharacter(text) {
          throw ParseFailure(
            diagnostic: .error(.forbiddenCharacter, "禁止された制御文字が含まれています。", line: lineNumber))
        }
        return (text, slice[next...])
      }
      if scalar == "\\" {
        let (decoded, afterEscape) = try decodeDoubleQuotedEscape(
          in: scalars, backslashIndex: index, lineNumber: lineNumber)
        output.append(decoded)
        index = afterEscape
        continue
      }
      output.append(scalar)
      index = scalars.index(after: index)
    }
    throw ParseFailure(
      diagnostic: .error(.invalidSyntax, "二重引用符の文字列が閉じられていません。", line: lineNumber))
  }

  static func parseSingleQuotedScalar(
    _ slice: Substring, lineNumber: Int
  ) throws -> (String, Substring) {
    var index = slice.index(after: slice.startIndex)
    var output = ""
    while index < slice.endIndex {
      let ch = slice[index]
      if ch == "'" {
        let next = slice.index(after: index)
        if next < slice.endIndex, slice[next] == "'" {
          output.append("'")
          index = slice.index(after: next)
          continue
        }
        if HarnessCatalogIdentifier.containsForbiddenScalarCharacter(output) {
          throw ParseFailure(
            diagnostic: .error(.forbiddenCharacter, "禁止された制御文字が含まれています。", line: lineNumber))
        }
        return (output, slice[next...])
      }
      output.append(ch)
      index = slice.index(after: index)
    }
    throw ParseFailure(
      diagnostic: .error(.invalidSyntax, "単一引用符の文字列が閉じられていません。", line: lineNumber))
  }

  static func hexDigitValue(_ scalar: UnicodeScalar) -> UInt32? {
    switch scalar.value {
    case 0x30...0x39: scalar.value - 0x30
    case 0x41...0x46: scalar.value - 0x41 + 10
    case 0x61...0x66: scalar.value - 0x61 + 10
    default: nil
    }
  }

  private static func decodeDoubleQuotedEscape(
    in scalars: Substring.UnicodeScalarView,
    backslashIndex: Substring.UnicodeScalarView.Index,
    lineNumber: Int
  ) throws -> (UnicodeScalar, Substring.UnicodeScalarView.Index) {
    let escIndex = scalars.index(after: backslashIndex)
    guard escIndex < scalars.endIndex else {
      throw ParseFailure(
        diagnostic: .error(.invalidEscape, "エスケープシーケンスが途中で終了しています。", line: lineNumber))
    }
    let code = scalars[escIndex]
    let next = scalars.index(after: escIndex)
    if let simple = simpleYAML12Escape(code) {
      return (simple, next)
    }
    switch code {
    case "x":
      return try decodeHexEscape(in: scalars, from: next, digits: 2, lineNumber: lineNumber)
    case "u":
      return try decodeHexEscape(in: scalars, from: next, digits: 4, lineNumber: lineNumber)
    case "U":
      return try decodeHexEscape(in: scalars, from: next, digits: 8, lineNumber: lineNumber)
    default:
      throw ParseFailure(
        diagnostic: .error(.invalidEscape, "未知のエスケープシーケンスです。", line: lineNumber))
    }
  }

  private static func simpleYAML12Escape(_ code: UnicodeScalar) -> UnicodeScalar? {
    switch code {
    case "\\": "\\"
    case "\"": "\""
    case "/": "/"
    case "0": UnicodeScalar(0x00)
    case "a": UnicodeScalar(0x07)
    case "b": UnicodeScalar(0x08)
    case "t": UnicodeScalar(0x09)
    case "n": UnicodeScalar(0x0A)
    case "v": UnicodeScalar(0x0B)
    case "f": UnicodeScalar(0x0C)
    case "r": UnicodeScalar(0x0D)
    case "e": UnicodeScalar(0x1B)
    case " ": UnicodeScalar(0x20)
    case "N": UnicodeScalar(0x85)
    case "_": UnicodeScalar(0xA0)
    case "L": UnicodeScalar(0x2028)
    case "P": UnicodeScalar(0x2029)
    default: nil
    }
  }

  private static func decodeHexEscape(
    in scalars: Substring.UnicodeScalarView,
    from start: Substring.UnicodeScalarView.Index,
    digits: Int,
    lineNumber: Int
  ) throws -> (UnicodeScalar, Substring.UnicodeScalarView.Index) {
    var cursor = start
    var value: UInt32 = 0
    for _ in 0..<digits {
      guard cursor < scalars.endIndex, let digit = hexDigitValue(scalars[cursor]) else {
        throw ParseFailure(
          diagnostic: .error(.invalidEscape, "16 進エスケープの形式が不正です。", line: lineNumber))
      }
      value = (value << 4) | digit
      cursor = scalars.index(after: cursor)
    }
    guard let scalar = UnicodeScalar(value) else {
      throw ParseFailure(
        diagnostic: .error(.invalidEscape, "不正な Unicode スカラー値（孤立サロゲート等）です。", line: lineNumber))
    }
    return (scalar, cursor)
  }
}
