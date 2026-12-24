import Foundation

/// プラグイン名・スキル名・役割名・MCP サーバー名・モデル名の字句規約。プラグイン・スキル・役割は単一セグメントと
/// 修飾名 `<plugin>:<name>` を 1 つの規則で扱う。MCP サーバー名はプラグイン修飾を持たない単一の名前空間。
enum HarnessIdentifier {
  static let maxSegmentBytes = 64
  static let maxQualifiedNameBytes = 129
  static let maxModelScalars = 256
  static let reservedStandaloneSkillName = "model"
  static let maxMCPServerNameBytes = 128
  static let reservedMCPServerNames = [
    HarnessMCPServer.serverName, HarnessControlMCPServer.serverName,
  ]

  /// 修飾名の構造化値。`plugin` が `nil` のときは単発（接頭辞なし）。順序は `rawValue` の生 UTF-8 昇順。
  struct QualifiedName: Hashable, Comparable, Sendable {
    let plugin: String?
    let localName: String

    var rawValue: String { plugin.map { "\($0):\(localName)" } ?? localName }

    static func < (lhs: Self, rhs: Self) -> Bool {
      lhs.rawValue.utf8.lexicographicallyPrecedes(rhs.rawValue.utf8)
    }
  }

  /// `^[a-z0-9][a-z0-9_-]*$` かつ 1〜64 バイト。
  static func isValidSegment(_ text: String) -> Bool {
    let bytes = text.utf8
    guard let first = bytes.first, bytes.count <= maxSegmentBytes, isLowerAlphaOrDigit(first)
    else { return false }
    return bytes.dropFirst().allSatisfy {
      isLowerAlphaOrDigit($0) || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_")
    }
  }

  static func isValidPluginName(_ name: String) -> Bool {
    isValidSegment(name)
  }

  /// 予約語 `model` は単発スキルだけに適用する（`<plugin>:model`・単発役割 `model`・プラグイン名 `model` は許容）。
  static func isReservedStandaloneSkillName(_ name: String) -> Bool {
    name == reservedStandaloneSkillName
  }

  static func isValidStandaloneSkillName(_ name: String) -> Bool {
    isValidSegment(name) && !isReservedStandaloneSkillName(name)
  }

  static func parseSkillName(_ name: String) -> QualifiedName? {
    guard let parsed = parseQualifiedName(name) else { return nil }
    if parsed.plugin == nil, isReservedStandaloneSkillName(parsed.localName) { return nil }
    return parsed
  }

  static func isValidSkillName(_ name: String) -> Bool {
    parseSkillName(name) != nil
  }

  static func parseRoleName(_ name: String) -> QualifiedName? {
    parseQualifiedName(name)
  }

  static func isValidRoleName(_ name: String) -> Bool {
    parseRoleName(name) != nil
  }

  /// `^[a-zA-Z0-9_-]+$` かつ 1〜128 バイト。
  static func isValidMCPServerName(_ name: String) -> Bool {
    let bytes = name.utf8
    guard !bytes.isEmpty, bytes.count <= maxMCPServerNameBytes else { return false }
    return bytes.allSatisfy {
      isLowerAlphaOrDigit($0) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0)
        || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_")
    }
  }

  /// Orbe 自身の MCP サーバー名（ASCII 大文字小文字を区別しない）。
  static func isReservedMCPServerName(_ name: String) -> Bool {
    reservedMCPServerNames.contains {
      name.utf8.count == $0.utf8.count && name.lowercased() == $0
    }
  }

  /// 1〜256 スカラー、前後に空白なし、不可視・なりすまし文字なし。
  static func isValidModelName(_ model: String) -> Bool {
    let scalars = model.unicodeScalars
    guard !scalars.isEmpty, scalars.count <= maxModelScalars else { return false }
    guard model.trimmingCharacters(in: .whitespacesAndNewlines) == model else { return false }
    return !scalars.contains {
      HarnessTextSanitizer.isHiddenOrSpoofingScalar($0, mode: .singleLineCommand)
    }
  }

  /// 禁止文字検査（NUL・DEL・`\t`/`\n` 以外の制御文字・Bidi 制御・行/段落区切り）。
  static func containsForbiddenScalarCharacter(_ text: String) -> Bool {
    containsForbiddenScalarCharacter(text[...].unicodeScalars)
  }

  static func containsForbiddenScalarCharacter(_ scalars: Substring.UnicodeScalarView) -> Bool {
    scalars.contains { scalar in
      if scalar.value == 0 || scalar.value == 0x7F { return true }
      let props = scalar.properties
      if props.isBidiControl { return true }
      switch props.generalCategory {
      case .control:
        return scalar != "\t" && scalar != "\n"
      case .lineSeparator, .paragraphSeparator:
        return true
      default:
        return false
      }
    }
  }

  private static func parseQualifiedName(_ name: String) -> QualifiedName? {
    guard name.utf8.count <= maxQualifiedNameBytes else { return nil }
    let parts = name.unicodeScalars.split(separator: ":", omittingEmptySubsequences: false)
      .map(String.init)
    switch parts.count {
    case 1:
      return isValidSegment(name) ? QualifiedName(plugin: nil, localName: name) : nil
    case 2:
      guard isValidSegment(parts[0]), isValidSegment(parts[1]) else { return nil }
      return QualifiedName(plugin: parts[0], localName: parts[1])
    default:
      return nil
    }
  }

  private static func isLowerAlphaOrDigit(_ byte: UInt8) -> Bool {
    (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
      || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
  }
}
