import Foundation

enum HarnessIdentifier {
  static let maxSegmentBytes = 64
  static let maxQualifiedNameBytes = 129
  static let maxModelScalars = 256
  static let reservedStandaloneSkillName = "model"
  static let maxMCPServerNameBytes = 128
  static let reservedMCPServerNames = [
    HarnessMCPServer.serverName, HarnessControlMCPServer.serverName,
  ]

  struct QualifiedName: Hashable, Comparable, Sendable {
    let plugin: String?
    let localName: String

    var rawValue: String { plugin.map { "\($0):\(localName)" } ?? localName }

    static func < (lhs: Self, rhs: Self) -> Bool {
      lhs.rawValue.utf8.lexicographicallyPrecedes(rhs.rawValue.utf8)
    }
  }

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

  static func parseAgentName(_ name: String) -> QualifiedName? {
    parseQualifiedName(name)
  }

  static func isValidAgentName(_ name: String) -> Bool {
    parseAgentName(name) != nil
  }

  static func isValidMCPServerName(_ name: String) -> Bool {
    let bytes = name.utf8
    guard !bytes.isEmpty, bytes.count <= maxMCPServerNameBytes else { return false }
    return bytes.allSatisfy {
      isLowerAlphaOrDigit($0) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0)
        || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_")
    }
  }

  static func isReservedMCPServerName(_ name: String) -> Bool {
    reservedMCPServerNames.contains {
      name.utf8.count == $0.utf8.count && name.lowercased() == $0
    }
  }

  static func isValidModelName(_ model: String) -> Bool {
    let scalars = model.unicodeScalars
    guard !scalars.isEmpty, scalars.count <= maxModelScalars else { return false }
    guard model.trimmingCharacters(in: .whitespacesAndNewlines) == model else { return false }
    return !scalars.contains {
      HarnessTextSanitizer.isHiddenOrSpoofingScalar($0, mode: .singleLineCommand)
    }
  }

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
