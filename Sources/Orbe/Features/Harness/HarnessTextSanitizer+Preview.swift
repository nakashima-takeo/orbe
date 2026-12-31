import Foundation

extension HarnessTextSanitizer {
  static func sanitizePermissionOptions(
    _ options: [HarnessACPPermissionOption]
  ) -> [HarnessACPPermissionOption] {
    options.map { option in
      let name =
        sanitizeOptionalApprovalSingleLine(option.name, limit: defaultTitleLimit)
        ?? sanitizeOptionalApprovalSingleLine(option.optionId, limit: defaultTitleLimit)
        ?? "option"
      return HarnessACPPermissionOption(optionId: option.optionId, name: name, kind: option.kind)
    }
  }

  static func formatJSONPreview(_ value: HarnessJSONValue, maxBytes: Int) -> HarnessPermissionText {
    var writer = BoundedJSONWriter(maxBytes: maxBytes)
    writer.writeValue(value, indent: 0)
    return HarnessPermissionText(text: writer.buffer, isTruncated: writer.truncated)
  }

  static func sanitizeMultilinePreview(_ raw: String, maxBytes: Int) -> HarnessPermissionText {
    let scalars = raw.unicodeScalars
    var index = scalars.startIndex
    var output = String.UnicodeScalarView()
    var usedBytes = 0

    while index < scalars.endIndex {
      let scalar = scalars[index]
      let next = scalars.index(after: index)
      if scalar == "\r", next < scalars.endIndex, scalars[next] == "\n" {
        index = next
        continue
      }
      index = next
      guard
        appendStrictMultilineScalar(
          scalar, maxBytes: maxBytes, output: &output, usedBytes: &usedBytes)
      else {
        return HarnessPermissionText(text: String(output), isTruncated: true)
      }
    }
    return HarnessPermissionText(text: String(output), isTruncated: false)
  }

  private static func appendStrictMultilineScalar(
    _ scalar: UnicodeScalar,
    maxBytes: Int,
    output: inout String.UnicodeScalarView,
    usedBytes: inout Int
  ) -> Bool {
    if isHiddenOrSpoofingScalar(scalar, mode: .multilineStrict) {
      let escaped = formatEscapedScalar(scalar)
      let len = escaped.utf8.count
      guard usedBytes + len <= maxBytes else { return false }
      output.append(contentsOf: escaped.unicodeScalars)
      usedBytes += len
      return true
    }
    let len = scalar.utf8.count
    guard usedBytes + len <= maxBytes else { return false }
    output.append(scalar)
    usedBytes += len
    return true
  }
}

private struct BoundedJSONWriter {
  let maxBytes: Int
  var buffer = ""
  var usedBytes = 0
  var truncated = false

  mutating func writeValue(_ value: HarnessJSONValue, indent: Int) {
    guard !truncated else { return }
    switch value {
    case .null:
      _ = appendAtom("null")
    case .bool(let flag):
      _ = appendAtom(flag ? "true" : "false")
    case .int(let number):
      _ = appendAtom(String(number))
    case .double(let number):
      _ = appendAtom(number.isFinite ? String(number) : "null")
    case .string(let text):
      writeString(text)
    case .array(let items):
      writeArray(items, indent: indent)
    case .object(let dict):
      writeObject(dict, indent: indent)
    }
  }

  private mutating func writeString(_ text: String) {
    guard appendAtom("\"") else { return }
    for scalar in text.unicodeScalars where !appendEscapedScalar(scalar) {
      return
    }
    _ = appendAtom("\"")
  }

  private mutating func appendEscapedScalar(_ scalar: UnicodeScalar) -> Bool {
    switch scalar {
    case "\"": return appendAtom("\\\"")
    case "\\": return appendAtom("\\\\")
    case "\n": return appendAtom("\\n")
    case "\r": return appendAtom("\\r")
    case "\t": return appendAtom("\\t")
    default:
      if scalar.value == 0x08 { return appendAtom("\\b") }
      if scalar.value == 0x0C { return appendAtom("\\f") }
      if HarnessTextSanitizer.isHiddenOrSpoofingScalar(scalar, mode: .singleLineCommand) {
        for unit in scalar.utf16 where !appendAtom(Self.unicodeEscape(unit)) {
          return false
        }
        return true
      }
      return appendAtom(String(scalar))
    }
  }

  private mutating func writeArray(_ items: [HarnessJSONValue], indent: Int) {
    guard !items.isEmpty else {
      _ = appendAtom("[]")
      return
    }
    guard appendAtom("[\n") else { return }
    let childIndent = indent + 2
    for (index, element) in items.enumerated() {
      guard appendIndent(childIndent) else { return }
      writeValue(element, indent: childIndent)
      guard !truncated else { return }
      guard appendAtom(index + 1 < items.count ? ",\n" : "\n") else { return }
    }
    guard appendIndent(indent) else { return }
    _ = appendAtom("]")
  }

  private mutating func writeObject(_ dict: [String: HarnessJSONValue], indent: Int) {
    guard !dict.isEmpty else {
      _ = appendAtom("{}")
      return
    }
    guard appendAtom("{\n") else { return }
    let childIndent = indent + 2
    let keys = dict.keys.sorted()
    for (index, key) in keys.enumerated() {
      guard appendIndent(childIndent) else { return }
      writeString(key)
      guard !truncated, appendAtom(": ") else { return }
      if let value = dict[key] {
        writeValue(value, indent: childIndent)
      }
      guard !truncated else { return }
      guard appendAtom(index + 1 < keys.count ? ",\n" : "\n") else { return }
    }
    guard appendIndent(indent) else { return }
    _ = appendAtom("}")
  }

  private mutating func appendIndent(_ spaces: Int) -> Bool {
    var remaining = spaces
    while remaining >= 2 {
      guard appendAtom("  ") else { return false }
      remaining -= 2
    }
    return true
  }

  private mutating func appendAtom(_ atom: String) -> Bool {
    let count = atom.utf8.count
    guard usedBytes + count <= maxBytes else {
      truncated = true
      return false
    }
    buffer.append(atom)
    usedBytes += count
    return true
  }

  private static func unicodeEscape(_ unit: UInt16) -> String {
    let hex = String(unit, radix: 16, uppercase: true)
    if hex.count >= 4 { return "\\u\(hex)" }
    return "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
  }
}
