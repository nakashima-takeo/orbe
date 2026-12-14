import Foundation

extension HarnessTextSanitizer {
  static let maxPermissionContentItems = 16
  static let maxPermissionContentBytes = 64 * 1024
  static let maxPermissionRawInputBytes = 16 * 1024

  private struct SanitizedPreviewText {
    let text: String
    let bytes: Int
    let truncated: Bool
  }

  private struct SanitizedDiff {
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
    var pathTruncated = false

    for item in items {
      guard result.count < maxPermissionContentItems, remaining > 0 else {
        return (result, true)
      }
      switch item {
      case .text(let raw):
        let safe = sanitizeMultilinePreview(raw, maxBytes: remaining)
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

  private static func sanitizePermissionDiff(
    path: String,
    oldText: String?,
    newText: String,
    remaining: Int
  ) -> SanitizedDiff? {
    let safePath = sanitizeTitleResult(path, limit: maxToolTitleLimit)
    guard let oldText else {
      let safeNew = truncateUTF8Scalars(newText, maxBytes: remaining)
      if safeNew.text.isEmpty, safeNew.truncated { return nil }
      return SanitizedDiff(
        item: .diff(path: safePath.text, oldText: nil, newText: safeNew.text),
        usedBytes: safeNew.bytes,
        bodyTruncated: safeNew.truncated,
        pathTruncated: safePath.truncated
      )
    }

    let (safeOld, safeNew) = splitDiffTexts(oldText: oldText, newText: newText, budget: remaining)
    if (safeOld.text.isEmpty && safeOld.truncated)
      || (safeNew.text.isEmpty && safeNew.truncated)
    {
      return nil
    }
    return SanitizedDiff(
      item: .diff(path: safePath.text, oldText: safeOld.text, newText: safeNew.text),
      usedBytes: safeOld.bytes + safeNew.bytes,
      bodyTruncated: safeOld.truncated || safeNew.truncated,
      pathTruncated: safePath.truncated
    )
  }

  private static func splitDiffTexts(
    oldText: String,
    newText: String,
    budget: Int
  ) -> (SanitizedPreviewText, SanitizedPreviewText) {
    let oldBytes = oldText.utf8.count
    let newBytes = newText.utf8.count
    if oldBytes + newBytes <= budget {
      return (
        SanitizedPreviewText(text: oldText, bytes: oldBytes, truncated: false),
        SanitizedPreviewText(text: newText, bytes: newBytes, truncated: false)
      )
    }
    let halfOld = budget / 2
    let halfNew = budget - halfOld
    let oldBudget: Int
    let newBudget: Int
    if oldBytes <= halfOld {
      oldBudget = oldBytes
      newBudget = budget - oldBudget
    } else if newBytes <= halfNew {
      newBudget = newBytes
      oldBudget = budget - newBudget
    } else {
      oldBudget = halfOld
      newBudget = halfNew
    }
    return (
      truncateUTF8Scalars(oldText, maxBytes: oldBudget),
      truncateUTF8Scalars(newText, maxBytes: newBudget)
    )
  }

  /// diff 本文は Trojan Source 等の可視化を `HarnessDiffBuilder` へ委ねるため文字を削らず UTF-8 スカラ境界で切り詰める。
  private static func truncateUTF8Scalars(
    _ raw: String,
    maxBytes: Int
  ) -> SanitizedPreviewText {
    guard !raw.isEmpty else { return SanitizedPreviewText(text: "", bytes: 0, truncated: false) }
    if raw.utf8.count <= maxBytes {
      return SanitizedPreviewText(text: raw, bytes: raw.utf8.count, truncated: false)
    }
    var usedBytes = 0
    let scalars = raw.unicodeScalars
    var index = scalars.startIndex
    while index < scalars.endIndex {
      let len = scalars[index].utf8.count
      if usedBytes + len > maxBytes {
        return SanitizedPreviewText(text: String(raw[..<index]), bytes: usedBytes, truncated: true)
      }
      usedBytes += len
      index = scalars.index(after: index)
    }
    return SanitizedPreviewText(text: raw, bytes: usedBytes, truncated: false)
  }

  private static func sanitizeMultilinePreview(
    _ raw: String,
    maxBytes: Int
  ) -> SanitizedPreviewText {
    guard !raw.isEmpty else { return SanitizedPreviewText(text: "", bytes: 0, truncated: false) }
    var output = String.UnicodeScalarView()
    var usedBytes = 0
    var prevWasCR = false

    for scalar in raw.unicodeScalars {
      if scalar == "\n", prevWasCR {
        prevWasCR = false
        continue
      }
      prevWasCR = scalar == "\r"
      guard let normalized = previewScalar(scalar) else { continue }
      let len = normalized.utf8.count
      if usedBytes + len > maxBytes {
        return SanitizedPreviewText(text: String(output), bytes: usedBytes, truncated: true)
      }
      output.append(normalized)
      usedBytes += len
    }
    return SanitizedPreviewText(text: String(output), bytes: usedBytes, truncated: false)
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
