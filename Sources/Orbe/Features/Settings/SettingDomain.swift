import Foundation

enum RootActivation: Equatable { case stepper, toggle, drillIn }

enum SettingDomain {
  case intRange(ClosedRange<Int>, step: Int, unit: String)
  case intChoices([Int], unit: String)
  case toggle
  case enumeration(values: () -> [String], dropsInvalidOnDecode: Bool = false)
  case stringMap(allowedKeys: () -> [String])
  case pathTemplate
  case launchCommand(defaultCommand: String)

  var typeName: String {
    switch self {
    case .intRange, .intChoices: return "int"
    case .toggle: return "bool"
    case .enumeration: return "enum"
    case .stringMap: return "map"
    case .pathTemplate, .launchCommand: return "string"
    }
  }

  func validate(_ jsonValue: Any) -> SettingValue? {
    switch self {
    case .intRange(let range, _, _):
      guard let v = Self.integer(jsonValue), range.contains(v) else { return nil }
      return .int(v)
    case .intChoices(let values, _):
      guard let v = Self.integer(jsonValue), values.contains(v) else { return nil }
      return .int(v)
    case .toggle:
      guard let v = jsonValue as? Bool else { return nil }
      return .bool(v)
    case .enumeration(let values, _):
      guard let s = jsonValue as? String else { return nil }
      let allowed = values()
      guard allowed.isEmpty || allowed.contains(s) else { return nil }
      return .string(s)
    case .stringMap:
      guard let m = jsonValue as? [String: String] else { return nil }
      return .stringMap(m)
    case .pathTemplate:
      guard let s = jsonValue as? String, WorktreePathTemplate.validate(s) == nil else {
        return nil
      }
      return .string(s)
    case .launchCommand:
      guard let s = jsonValue as? String,
        case .success(let normalized) = AgentLaunchCommand.validateForSave(s)
      else { return nil }
      return .string(normalized)
    }
  }

  private static func integer(_ jsonValue: Any) -> Int? {
    let isBool = (jsonValue as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
    return isBool ? nil : jsonValue as? Int
  }

  func decodeValue<K: CodingKey>(from c: KeyedDecodingContainer<K>, forKey key: K) throws
    -> SettingValue
  {
    switch self {
    case .intRange(let range, _, _):
      let v = try c.decode(Int.self, forKey: key)
      return .int(min(range.upperBound, max(range.lowerBound, v)))
    case .intChoices(let values, _):
      let v = try c.decode(Int.self, forKey: key)
      guard values.contains(v) else {
        throw DecodingError.dataCorruptedError(
          forKey: key, in: c, debugDescription: "invalid integer choice")
      }
      return .int(v)
    case .toggle: return .bool(try c.decode(Bool.self, forKey: key))
    case .enumeration(let values, let dropsInvalidOnDecode):
      let raw = try c.decode(String.self, forKey: key)
      if dropsInvalidOnDecode {
        let allowed = values()
        guard allowed.isEmpty || allowed.contains(raw) else {
          throw DecodingError.dataCorruptedError(
            forKey: key, in: c, debugDescription: "invalid enumeration value")
        }
      }
      return .string(raw)
    case .pathTemplate:
      let raw = try c.decode(String.self, forKey: key)
      guard WorktreePathTemplate.validate(raw) == nil else {
        throw DecodingError.dataCorruptedError(
          forKey: key, in: c, debugDescription: "invalid worktree path template")
      }
      return .string(raw)
    case .launchCommand:
      let raw = try c.decode(String.self, forKey: key)
      guard case .success(let normalized) = AgentLaunchCommand.normalizeAndCheckSyntax(raw) else {
        throw DecodingError.dataCorruptedError(
          forKey: key, in: c, debugDescription: "invalid agent launch command")
      }
      return .string(normalized)
    case .stringMap: return .stringMap(try c.decode([String: String].self, forKey: key))
    }
  }
}
