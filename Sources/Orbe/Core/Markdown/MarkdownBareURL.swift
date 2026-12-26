import Foundation
import OrbeEditorCore
import cmark_gfm

enum MarkdownBareURL {
  private final class ExtensionBox: @unchecked Sendable {
    let pointer: UnsafeMutablePointer<cmark_syntax_extension>

    init(schemes: LinkDetector.Schemes) {
      let ext = cmark_syntax_extension_new("orbe_bare_url")!
      cmark_syntax_extension_set_match_inline_func(ext, matchBareURL)
      cmark_syntax_extension_set_private(
        ext, UnsafeMutableRawPointer(bitPattern: Int(schemes.rawValue)), nil)
      let mem = cmark_get_default_mem_allocator()
      let colon = UnsafeMutableRawPointer(bitPattern: Int(UInt8(ascii: ":")))
      let chars = cmark_llist_append(mem, nil, colon)
      cmark_syntax_extension_set_special_inline_chars(ext, chars)
      self.pointer = ext
    }
  }

  private static let extensions: [UInt8: ExtensionBox] = Dictionary(
    uniqueKeysWithValues: (UInt8(1)...UInt8(7)).map { raw in
      (raw, ExtensionBox(schemes: LinkDetector.Schemes(rawValue: raw)))
    }
  )

  static func syntaxExtension(
    for schemes: LinkDetector.Schemes
  ) -> UnsafeMutablePointer<cmark_syntax_extension>? {
    guard !schemes.isEmpty else { return nil }
    return extensions[schemes.rawValue]?.pointer
  }
}

private let matchBareURL: cmark_match_inline_func = { ext, _, parent, character, inlineParser in
  guard character == UInt8(ascii: ":"),
    let ext, let parent, let inlineParser,
    let chunk = cmark_inline_parser_get_chunk(inlineParser),
    let base = chunk.pointee.data
  else { return nil }

  let rawSchemes = UInt8(
    truncatingIfNeeded: Int(bitPattern: cmark_syntax_extension_get_private(ext)))
  let schemes = LinkDetector.Schemes(rawValue: rawSchemes)
  let length = Int(chunk.pointee.len)
  let offset = Int(cmark_inline_parser_get_offset(inlineParser))
  guard offset > 0, offset < length else { return nil }

  let bytes = UnsafeBufferPointer(start: base, count: length)
  guard let schemeStart = matchedSchemeStart(in: bytes, colonAt: offset, schemes: schemes),
    precedingTextMatchesScheme(
      parent: parent, base: base, schemeStart: schemeStart, colonAt: offset)
  else { return nil }

  let sliceEnd = rawCandidateEnd(in: bytes, from: offset + 1)
  guard sliceEnd > offset + 1,
    let slice = String(bytes: bytes[schemeStart..<sliceEnd], encoding: .utf8),
    let candidate = LinkDetector.bareURLPrefix(
      in: slice, schemes: schemes, trimsMarkdownDelimiters: true)
  else { return nil }

  let matchedUTF8Count = candidate.utf8.count
  let schemeLength = offset - schemeStart
  let line = cmark_inline_parser_get_line(inlineParser)
  let startColumn = cmark_inline_parser_get_column(inlineParser) - Int32(schemeLength)

  cmark_node_unput(parent, Int32(schemeLength))
  cmark_inline_parser_set_offset(inlineParser, Int32(schemeStart + matchedUTF8Count))

  guard let node = cmark_node_new_with_mem(CMARK_NODE_CUSTOM_INLINE, cmark_node_mem(parent)) else {
    return nil
  }
  let raw = String(candidate)
  _ = raw.withCString { cmark_node_set_on_enter(node, $0) }
  node.pointee.start_line = line
  node.pointee.end_line = line
  node.pointee.start_column = max(1, startColumn)
  node.pointee.end_column = max(
    node.pointee.start_column, cmark_inline_parser_get_column(inlineParser) - 1)
  return node
}

private func matchedSchemeStart(
  in bytes: UnsafeBufferPointer<UInt8>,
  colonAt offset: Int,
  schemes: LinkDetector.Schemes
) -> Int? {
  let hasAuthority =
    offset + 2 < bytes.count
    && bytes[offset + 1] == UInt8(ascii: "/")
    && bytes[offset + 2] == UInt8(ascii: "/")
  if schemes.contains(.web), hasAuthority {
    if let start = matchPrecedingASCII("https", in: bytes, before: offset) { return start }
    if let start = matchPrecedingASCII("http", in: bytes, before: offset) { return start }
  }
  if schemes.contains(.mailto),
    let start = matchPrecedingASCII("mailto", in: bytes, before: offset)
  {
    return start
  }
  if schemes.contains(.file), hasAuthority,
    let start = matchPrecedingASCII("file", in: bytes, before: offset, caseSensitive: true)
  {
    return start
  }
  return nil
}

private func matchPrecedingASCII(
  _ expected: StaticString,
  in bytes: UnsafeBufferPointer<UInt8>,
  before offset: Int,
  caseSensitive: Bool = false
) -> Int? {
  let count = expected.utf8CodeUnitCount
  let start = offset - count
  guard start >= 0 else { return nil }
  if start > 0, isASCIISchemeByte(bytes[start - 1]) { return nil }
  let matched = expected.withUTF8Buffer { expectedBytes in
    for idx in 0..<count {
      let raw = bytes[start + idx]
      let normalized = (!caseSensitive && raw >= 0x41 && raw <= 0x5A) ? (raw + 0x20) : raw
      guard normalized == expectedBytes[idx] else { return false }
    }
    return true
  }
  return matched ? start : nil
}

private func isASCIISchemeByte(_ byte: UInt8) -> Bool {
  (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    || (byte >= 0x30 && byte <= 0x39) || byte == 0x2B || byte == 0x2D || byte == 0x2E
}

private func precedingTextMatchesScheme(
  parent: UnsafeMutablePointer<cmark_node>,
  base: UnsafeMutablePointer<UInt8>,
  schemeStart: Int,
  colonAt offset: Int
) -> Bool {
  guard let last = cmark_node_last_child(parent),
    cmark_node_get_type(last) == CMARK_NODE_TEXT
  else { return false }
  let literal = last.pointee.as.literal
  let schemeLength = offset - schemeStart
  guard literal.alloc == 0,
    Int(literal.len) >= schemeLength,
    let literalData = literal.data
  else { return false }
  return literalData.advanced(by: Int(literal.len)) == base.advanced(by: offset)
}

private func rawCandidateEnd(in bytes: UnsafeBufferPointer<UInt8>, from start: Int) -> Int {
  var cursor = start
  while cursor < bytes.count {
    switch bytes[cursor] {
    case 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0x22, 0x3C, 0x3E, 0x60:
      return cursor
    default:
      cursor += 1
    }
  }
  return cursor
}
