import Foundation

extension HarnessTextSanitizer {
  static let maxPermissionContentItems = 16
  static let maxPermissionContentBytes = 64 * 1024
  static let maxPermissionScanScalars = maxPermissionContentBytes * 8
  static let maxPermissionRawInputBytes = 16 * 1024

  struct SanitizedPreviewText {
    let text: String
    let bytes: Int
    let scanned: Int
    let truncated: Bool
  }

  struct SanitizedDiff {
    let item: HarnessACPToolContent
    let usedBytes: Int
    let bodyTruncated: Bool
    let pathTruncated: Bool
  }

  static func sanitizePermissionOptions(
    _ options: [HarnessACPPermissionOption]
  ) -> [HarnessACPPermissionOption] {
    options.map { option in
      let name =
        sanitizeOptionalTitle(option.name, limit: defaultTitleLimit)
        ?? sanitizeOptionalTitle(option.optionId, limit: defaultTitleLimit)
        ?? "option"
      return HarnessACPPermissionOption(optionId: option.optionId, name: name, kind: option.kind)
    }
  }

  static func sanitizePermissionContent(
    _ items: [HarnessACPToolContent]?
  ) -> (items: [HarnessACPToolContent], truncated: Bool) {
    guard let items, !items.isEmpty else { return ([], false) }
    var result: [HarnessACPToolContent] = []
    var remaining = maxPermissionContentBytes
    var remainingScan = maxPermissionScanScalars
    var pathTruncated = false

    for item in items {
      guard result.count < maxPermissionContentItems, remaining > 0 else {
        return (result, true)
      }
      switch item {
      case .text(let raw):
        let safe = sanitizeMultilinePreview(
          raw, maxBytes: remaining, maxScanned: remainingScan)
        remainingScan = max(0, remainingScan - safe.scanned)
        if safe.text.isEmpty, safe.truncated {
          return (result, true)
        }
        remaining -= safe.bytes
        result.append(.text(safe.text))
        if safe.truncated { return (result, true) }
      case .diff(let path, let oldText, let newText):
        guard
          let diff = sanitizePermissionDiff(
            path: path, oldText: oldText, newText: newText, remaining: remaining)
        else {
          return (result, true)
        }
        remaining -= diff.usedBytes
        result.append(diff.item)
        if diff.pathTruncated { pathTruncated = true }
        if diff.bodyTruncated { return (result, true) }
      }
    }
    return (result, pathTruncated)
  }

  static func formatPermissionRawInput(
    _ value: HarnessJSONValue?
  ) -> (text: String?, truncated: Bool) {
    guard let value else { return (nil, false) }
    var writer = BoundedJSONWriter(maxBytes: maxPermissionRawInputBytes)
    writer.writeValue(value, indent: 0)
    return (writer.buffer, writer.truncated)
  }

  private static func sanitizeMultilinePreview(
    _ raw: String,
    maxBytes: Int,
    maxScanned: Int
  ) -> SanitizedPreviewText {
    guard !raw.isEmpty else {
      return SanitizedPreviewText(text: "", bytes: 0, scanned: 0, truncated: false)
    }
    guard maxBytes > 0, maxScanned > 0 else {
      return SanitizedPreviewText(text: "", bytes: 0, scanned: 0, truncated: true)
    }
    let scalars = raw.unicodeScalars
    var index = scalars.startIndex
    var output = String.UnicodeScalarView()
    var usedBytes = 0
    var scanned = 0

    while index < scalars.endIndex {
      if scanned >= maxScanned {
        return SanitizedPreviewText(
          text: String(output), bytes: usedBytes, scanned: scanned, truncated: true)
      }
      let scalar = scalars[index]
      scanned += 1
      if scalar.value == 0x1B {
        index = skipEscapeSequence(
          in: scalars, from: index, scanned: &scanned, maxScanned: maxScanned)
        continue
      }
      if scalar == "\r" {
        let next = scalars.index(after: index)
        if next < scalars.endIndex, scalars[next] == "\n" {
          scanned += 1
          index = scalars.index(after: next)
        } else {
          index = next
        }
        guard usedBytes + 1 <= maxBytes else {
          return SanitizedPreviewText(
            text: String(output), bytes: usedBytes, scanned: scanned, truncated: true)
        }
        output.append("\n")
        usedBytes += 1
        continue
      }
      index = scalars.index(after: index)
      guard let normalized = previewScalar(scalar) else { continue }
      let len = normalized.utf8.count
      guard usedBytes + len <= maxBytes else {
        return SanitizedPreviewText(
          text: String(output), bytes: usedBytes, scanned: scanned, truncated: true)
      }
      output.append(normalized)
      usedBytes += len
    }
    return SanitizedPreviewText(
      text: String(output), bytes: usedBytes, scanned: scanned, truncated: false)
  }

  private static func previewScalar(_ scalar: UnicodeScalar) -> UnicodeScalar? {
    if isTagScalar(scalar) { return nil }
    if scalar == "\r" { return "\n" }
    let props = scalar.properties
    if props.isBidiControl { return nil }
    switch props.generalCategory {
    case .control:
      return (scalar == "\n" || scalar == "\t") ? scalar : nil
    case .lineSeparator, .paragraphSeparator:
      return "\n"
    default:
      return scalar
    }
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
      let props = scalar.properties
      if HarnessTextSanitizer.isTagScalar(scalar)
        || props.isBidiControl || props.generalCategory == .control
        || props.generalCategory == .lineSeparator || props.generalCategory == .paragraphSeparator
      {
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
