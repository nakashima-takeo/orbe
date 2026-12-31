import OrbeTerminalCore

struct WireKeyPress: Codable {
  private static let modifierNames: [(modifier: TerminalKeyPress.Modifiers, name: String)] = [
    (.shift, "shift"), (.control, "control"), (.alt, "alt"), (.command, "command"),
  ]

  var value: TerminalKeyPress

  private enum CodingKeys: CodingKey {
    case key, character, modifiers
  }

  init(value: TerminalKeyPress) {
    self.value = value
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    var modifiers: TerminalKeyPress.Modifiers = []
    for name in try content.decode([String].self, forKey: .modifiers) {
      let known = Self.modifierNames.first { $0.name == name }
      modifiers.insert(try Self.readable(known?.modifier, .modifiers, in: content))
    }
    value = TerminalKeyPress(try Self.key(in: content), modifiers: modifiers)
  }

  func encode(to encoder: any Encoder) throws {
    var content = encoder.container(keyedBy: CodingKeys.self)
    switch value.key {
    case .named(let key): try content.encode(key.wireName, forKey: .key)
    case .character(let character): try content.encode(String(character), forKey: .character)
    }
    let names = Self.modifierNames.filter { value.modifiers.contains($0.modifier) }.map(\.name)
    try content.encode(names, forKey: .modifiers)
  }

  private static func key(
    in content: KeyedDecodingContainer<CodingKeys>
  ) throws -> TerminalKeyPress.Key {
    if let character = try content.decodeIfPresent(String.self, forKey: .character) {
      return .character(try readable(Unicode.Scalar(character), .character, in: content))
    }
    let name = try content.decode(String.self, forKey: .key)
    let key = TerminalKeyPress.NamedKey.allCases.first { $0.wireName == name }
    return .named(try readable(key, .key, in: content))
  }

  private static func readable<Value>(
    _ value: Value?, _ key: CodingKeys, in content: KeyedDecodingContainer<CodingKeys>
  ) throws -> Value {
    guard let value else {
      throw DecodingError.dataCorruptedError(
        forKey: key, in: content, debugDescription: "unknown value")
    }
    return value
  }
}

extension TerminalKeyPress.NamedKey: WireNamed {
  var wireName: String {
    switch self {
    case .enter: "enter"
    case .tab: "tab"
    case .escape: "escape"
    case .space: "space"
    case .backspace: "backspace"
    case .delete: "delete"
    case .up: "up"
    case .down: "down"
    case .left: "left"
    case .right: "right"
    case .home: "home"
    case .end: "end"
    case .pageUp: "pageUp"
    case .pageDown: "pageDown"
    }
  }
}
