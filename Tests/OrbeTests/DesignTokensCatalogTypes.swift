import AppKit
import OrbeEditorCore

@testable import Orbe

struct DesignTokenCatalogEntry<Value> {
  let name: String
  let file: String
  let value: Value
}

enum ColorTokenValue {
  case single(NSColor)
  case palette([NSColor])
  case roleLookup([SyntaxRole: NSColor])

  static func wrap(_ value: NSColor) -> Self { .single(value) }
  static func wrap(_ value: [NSColor]) -> Self { .palette(value) }
  static func wrap(_ value: [SyntaxRole: NSColor]) -> Self { .roleLookup(value) }
}

enum TypographyTokenValue {
  case font(NSFont)
  case metric(CGFloat)

  static func wrap(_ value: NSFont) -> Self { .font(value) }
  static func wrap(_ value: CGFloat) -> Self { .metric(value) }
}

enum LayoutTokenValue {
  case cgFloat(CGFloat)
  case int(Int)

  static func wrap(_ value: CGFloat) -> Self { .cgFloat(value) }
  static func wrap(_ value: Int) -> Self { .int(value) }
}

struct OpacityTokenValue {
  let number: Double

  static func wrap(_ value: CGFloat) -> Self { Self(number: Double(value)) }
  static func wrap(_ value: Double) -> Self { Self(number: value) }
}

struct ScalarTokenValue {
  let number: Double

  static func wrap(_ value: CGFloat) -> Self { Self(number: Double(value)) }
}

typealias SpaceTokenValue = ScalarTokenValue
typealias RadiusTokenValue = ScalarTokenValue
typealias StrokeTokenValue = ScalarTokenValue

enum MotionTokenValue {
  case number(Double)
  case bezier(CGPoint, CGPoint)

  static func wrap(_ value: Double) -> Self { .number(value) }
  static func wrap(_ value: CGFloat) -> Self { .number(Double(value)) }
  static func wrap(_ value: (p1: CGPoint, p2: CGPoint)) -> Self { .bezier(value.p1, value.p2) }
}

struct TokenRGBA: CustomStringConvertible {
  let rgb: Int
  let alpha: Double

  var description: String { String(format: "#%06x @ %.6f", rgb, alpha) }

  func matches(_ other: Self) -> Bool {
    rgb == other.rgb && abs(alpha - other.alpha) <= 1e-4
  }
}

struct TokenFormatError: Error, CustomStringConvertible {
  let description: String
}

struct TokenJSON {
  let path: String
  let raw: Any

  static func document(_ data: Data) throws -> Self {
    let root = Self(path: "tokens.json", raw: try JSONSerialization.jsonObject(with: data))
    try root.validateStructure(data)
    try root.require([
      "$meta", "color", "fill", "opacity", "type", "space", "layout", "radius", "stroke", "motion",
    ])
    let meta = root["$meta"]
    try meta.require(["name", "version", "direction", "appearances", "note"])
    for key in ["name", "direction", "note"] {
      _ = try meta[key].text()
    }
    guard try meta["version"].text().wholeMatch(of: #/[0-9]+\.[0-9]+\.[0-9]+/#) != nil,
      let modes = meta["appearances"].raw as? [String], modes.sorted() == ["dark", "light"]
    else { throw meta.invalid("バージョンまたは外観の指定") }
    return root
  }

  private func validateStructure(_ data: Data) throws {
    guard let source = String(data: data, encoding: .utf8) else { throw invalid("文字コード") }
    let syntax = #/"(?:[^"\\]|\\.)*"|:|,\s*[}\]]/#
    var fieldCount = 0
    for match in source.matches(of: syntax) {
      switch match.output.first {
      case ":": fieldCount += 1
      case ",": throw invalid("末尾のカンマ")
      default: break
      }
    }
    guard fieldCount == decodedFieldCount(raw) else { throw invalid("キーの重複") }
  }

  private func decodedFieldCount(_ value: Any) -> Int {
    guard let fields = value as? [String: Any] else { return 0 }
    return fields.values.reduce(fields.count) { $0 + decodedFieldCount($1) }
  }

  subscript(key: String) -> Self {
    Self(path: "\(path).\(key)", raw: (raw as? [String: Any])?[key] ?? NSNull())
  }

  func invalid(_ reason: String) -> TokenFormatError {
    TokenFormatError(description: "\(path) の\(reason)が不正です。")
  }

  func object() throws -> [String: Self] {
    guard let fields = raw as? [String: Any] else { throw invalid("オブジェクト形式") }
    var result: [String: Self] = [:]
    for (key, value) in fields {
      result[key] = Self(path: "\(path).\(key)", raw: value)
    }
    return result
  }

  func require(_ keys: Set<String>, optional: Set<String> = []) throws {
    let fields = try object()
    let missing = keys.subtracting(fields.keys)
    let unknown = Set(fields.keys).subtracting(keys).subtracting(optional)
    guard missing.isEmpty, unknown.isEmpty else {
      throw invalid("フィールド（不足 \(missing.sorted())、未定義 \(unknown.sorted())）")
    }
    if let use = fields["use"] { _ = try use.text() }
  }

  func text() throws -> String {
    guard let string = raw as? String,
      !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { throw invalid("文字列") }
    return string
  }

  private func numericValue() throws -> NSNumber {
    guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
      number.doubleValue.isFinite
    else { throw invalid("数値") }
    return number
  }

  func number() throws -> Double { try numericValue().doubleValue }

  func integer() throws -> Int {
    let value = try numericValue()
    guard !CFNumberIsFloatType(value), let integer = Int(value.stringValue) else {
      throw invalid("整数値")
    }
    return integer
  }

  func ratio() throws -> Double {
    guard let parts = try text().wholeMatch(of: #/([1-9][0-9]*)/([1-9][0-9]*)/#),
      let numerator = Int(parts.1), let denominator = Int(parts.2)
    else { throw invalid("正整数比") }
    return Double(numerator) / Double(denominator)
  }

  func bezier() throws -> [Double] {
    guard let match = try text().wholeMatch(of: #/cubic-bezier\(([^()]+)\)/#)
    else { throw invalid("ベジェ曲線の書式") }
    let parts = match.1.split(separator: ",", omittingEmptySubsequences: false)
    guard parts.count == 4 else { throw invalid("ベジェ曲線の座標数") }
    return try parts.map {
      let component = $0.trimmingCharacters(in: .whitespaces)
      guard component.wholeMatch(of: #/-?[0-9]+(?:\.[0-9]+)?/#) != nil,
        let value = Double(component), value.isFinite
      else { throw invalid("ベジェ曲線の座標") }
      return value
    }
  }
}

extension TokenJSON {
  func typography() throws -> [String: Self] {
    let fields = try object()
    var tokens: [String: Self] = [:]
    let metrics = ["lineHeight": "LineHeight", "tracking": "Tracking", "line": "Line"]
    for (name, entry) in fields {
      let properties = try entry.object()
      if let value = properties["value"] {
        try entry.require(["value", "use"])
        _ = try value.number()
        tokens[name] = value
        continue
      }
      try entry.require(
        ["size", "weight", "family"], optional: ["digits", "lineHeight", "tracking", "line", "use"])
      tokens[name] = entry
      for (field, suffix) in metrics {
        let key = name + suffix
        guard fields[key] == nil else { throw entry.invalid("従属メトリクス \(key) の配置") }
        if let value = properties[field] { tokens[key] = value }
      }
    }
    return tokens
  }

  func font() throws -> NSFont {
    let size = CGFloat(try self["size"].number())
    guard size > 0 else { throw invalid("フォントサイズ") }
    let weight: NSFont.Weight
    switch try self["weight"].text() {
    case "regular": weight = .regular
    case "medium": weight = .medium
    case "semibold": weight = .semibold
    default: throw invalid("ウェイト")
    }
    let digits = try object()["digits"]?.text()
    switch (try self["family"].text(), digits) {
    case ("system", nil): return .systemFont(ofSize: size, weight: weight)
    case ("monospaced", nil): return .monospacedSystemFont(ofSize: size, weight: weight)
    case ("system", "monospaced"): return .monospacedDigitSystemFont(ofSize: size, weight: weight)
    default: throw invalid("書体と数字の組み合わせ")
    }
  }
}

extension TokenJSON {
  func colorEntries() throws -> [String: Self] {
    let colors = try self["color"].object()
    var result: [String: Self] = [:]
    for (key, entry) in colors {
      try entry.require(["dark", "light"], optional: ["use"])
      guard key.wholeMatch(of: #/[a-z][A-Za-z0-9]*(?:\.[a-z0-9][A-Za-z0-9]*)*/#) != nil
      else { throw entry.invalid("色名") }
      let parts = key.split(separator: ".")
      let name = parts.dropFirst().reduce(String(parts[0])) {
        $0 + $1.prefix(1).uppercased() + $1.dropFirst()
      }
      guard result.updateValue(entry, forKey: name) == nil else {
        throw entry.invalid("色名 \(name) の重複")
      }
    }
    let fill = self["fill"]
    try fill.require(["selection", "hover"])
    for (name, entry) in try fill.object() {
      try entry.require(["color", "alpha"])
      try entry["alpha"].require(["dark", "light"])
      let reference = try entry["color"].text()
      guard colors[reference] != nil else { throw entry.invalid("参照先 \(reference)") }
      guard result.updateValue(entry, forKey: name + "Fill") == nil else {
        throw entry.invalid("色名 \(name)Fill の重複")
      }
    }
    return result
  }

  func rgba(mode: String, colors: Self) throws -> TokenRGBA {
    if let reference = try object()["color"] {
      let base = try colors[reference.text()][mode].rgba()
      let alpha = try self["alpha"][mode].number()
      guard (0...1).contains(alpha) else { throw invalid("不透明度") }
      return TokenRGBA(rgb: base.rgb, alpha: alpha)
    }
    return try self[mode].rgba()
  }

  private func rgba() throws -> TokenRGBA {
    let string = try text()
    if let hex = string.wholeMatch(of: #/#([0-9a-fA-F]{6})/#), let rgb = Int(hex.1, radix: 16) {
      return TokenRGBA(rgb: rgb, alpha: 1)
    }
    let pattern = #/rgba\(([0-9]{1,3}),([0-9]{1,3}),([0-9]{1,3}),([01](?:\.[0-9]+)?)\)/#
    guard let match = string.wholeMatch(of: pattern), let red = UInt8(match.1),
      let green = UInt8(match.2), let blue = UInt8(match.3), let alpha = Double(match.4),
      (0...1).contains(alpha)
    else { throw invalid("sRGB 色 \(string)") }
    let rgb = (Int(red) << 16) | (Int(green) << 8) | Int(blue)
    return TokenRGBA(rgb: rgb, alpha: alpha)
  }

  func palette(mode: String) throws -> [TokenRGBA] {
    let pattern = #/WorktreePalette\.(light|dark)\[0…([0-9]+)\](?: @ ([01](?:\.[0-9]+)?))?/#
    let string = try self[mode].text()
    let palette = mode == "dark" ? WorktreePalette.dark : WorktreePalette.light
    guard let match = string.wholeMatch(of: pattern), match.1 == mode,
      match.2 == String(WorktreePalette.count - 1), palette.count == WorktreePalette.count,
      let alpha = Double(match.3 ?? "1"), (0...1).contains(alpha)
    else { throw invalid("worktree パレット \(string)") }
    return palette.map { TokenRGBA(rgb: $0, alpha: alpha) }
  }
}
