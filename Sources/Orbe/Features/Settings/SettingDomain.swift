import Foundation

enum RootActivation: Equatable { case stepper, toggle, drillIn }

enum SettingDomain {
  case intRange(ClosedRange<Int>, step: Int, unit: String)
  case intChoices([Int], unit: String)
  case toggle
  case enumeration([String])
  case fontFamily
  case openEnumeration
  case stringMap(allowedKeys: [String])
  case customSoundSource
  case pathTemplate
  case launchCommand(defaultCommand: String)

  var typeName: String {
    switch self {
    case .intRange, .intChoices: return "int"
    case .toggle: return "bool"
    case .enumeration, .fontFamily, .openEnumeration: return "enum"
    case .stringMap, .customSoundSource: return "map"
    case .pathTemplate, .launchCommand: return "string"
    }
  }

  func validate(_ jsonValue: Any) -> SettingValue? {
    decodeRaw(jsonValue).flatMap { normalize($0, mode: .write) }
  }

  func decodeValue<K: CodingKey>(from c: KeyedDecodingContainer<K>, forKey key: K) throws
    -> SettingValue
  {
    let raw = try decodeRaw(from: c, forKey: key)
    guard let value = normalizeForDecode(raw) else {
      throw DecodingError.dataCorruptedError(
        forKey: key, in: c, debugDescription: "invalid setting value")
    }
    return value
  }

  func normalizeForDecode(_ value: SettingValue) -> SettingValue? {
    normalize(value, mode: .decode)
  }

  static func isNonEmptySingleLine(_ s: String) -> Bool {
    !s.trimmingCharacters(in: .whitespaces).isEmpty
      && !AgentLaunchCommand.containsControlCharacter(s)
  }

  private enum ValidationMode { case write, decode }

  private func normalize(_ value: SettingValue, mode: ValidationMode) -> SettingValue? {
    switch self {
    case .intRange(let range, _, _):
      guard case .int(let n) = value, mode == .decode || range.contains(n) else { return nil }
      return .int(min(range.upperBound, max(range.lowerBound, n)))
    case .intChoices(let values, _):
      guard case .int(let n) = value, values.contains(n) else { return nil }
      return value
    case .toggle:
      guard case .bool = value else { return nil }
      return value
    case .enumeration(let values):
      guard case .string(let s) = value, values.contains(s) else { return nil }
      return value
    case .fontFamily, .openEnumeration:
      guard case .string(let s) = value, Self.isNonEmptySingleLine(s) else { return nil }
      if case .fontFamily = self, mode == .write, !FontCatalog.names().contains(s) { return nil }
      return value
    case .stringMap:
      guard case .stringMap = value else { return nil }
      return value
    case .customSoundSource:
      switch mode {
      case .write:
        guard case .stringMap(let map) = value,
          Set(map.keys).isSubset(of: CustomSoundSource.jsonKeySet)
        else { return nil }
        return CustomSoundSource(settingValue: value)?.settingValue
      case .decode:
        return CustomSoundSource(decodingSettingValue: value)?.settingValue
      }
    case .pathTemplate:
      guard case .string(let s) = value, WorktreePathTemplate.validate(s) == nil else { return nil }
      return value
    case .launchCommand:
      let validate =
        mode == .write
        ? AgentLaunchCommand.validateForSave : AgentLaunchCommand.normalizeAndCheckSyntax
      guard case .string(let s) = value, case .success(let normalized) = validate(s) else {
        return nil
      }
      return .string(normalized)
    }
  }

  private func decodeRaw(_ jsonValue: Any) -> SettingValue? {
    switch self {
    case .intRange, .intChoices: return Self.integer(jsonValue).map(SettingValue.int)
    case .toggle: return Self.boolean(jsonValue).map(SettingValue.bool)
    case .enumeration, .fontFamily, .openEnumeration, .pathTemplate, .launchCommand:
      return (jsonValue as? String).map(SettingValue.string)
    case .stringMap, .customSoundSource:
      return (jsonValue as? [String: String]).map(SettingValue.stringMap)
    }
  }

  private func decodeRaw<K: CodingKey>(from c: KeyedDecodingContainer<K>, forKey key: K) throws
    -> SettingValue
  {
    switch self {
    case .intRange, .intChoices: return .int(try c.decode(Int.self, forKey: key))
    case .toggle: return .bool(try c.decode(Bool.self, forKey: key))
    case .enumeration, .fontFamily, .openEnumeration, .pathTemplate, .launchCommand:
      return .string(try c.decode(String.self, forKey: key))
    case .stringMap, .customSoundSource:
      return .stringMap(try c.decode([String: String].self, forKey: key))
    }
  }

  private static func isCFBoolean(_ value: Any) -> Bool {
    (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
  }

  private static func integer(_ value: Any) -> Int? {
    isCFBoolean(value) ? nil : value as? Int
  }

  private static func boolean(_ value: Any) -> Bool? {
    isCFBoolean(value) ? value as? Bool : nil
  }
}
