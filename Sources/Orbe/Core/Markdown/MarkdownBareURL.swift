import Foundation
import OrbeEditorCore
import cmark_gfm

struct URLAtom {
  let rawStart: Int
  let rawEnd: Int
  let scalar: Unicode.Scalar
  let isEscaped: Bool
}

final class BareURLContext {
  let schemes: LinkDetector.Schemes
  var delimiterTracker = DelimiterTracker()
  var bracketIndex = BracketLinkIndex()
  var atoms: [URLAtom] = []
  private var refLabels: Set<String>?
  private var containerParent: UnsafeMutableRawPointer?
  private var containerData: UnsafeMutablePointer<UInt8>?
  private var containerLength = -1
  private var lastOffset = -1

  init(schemes: LinkDetector.Schemes) {
    self.schemes = schemes
  }

  func prepare(
    parent: UnsafeMutablePointer<cmark_node>,
    data: UnsafeMutablePointer<UInt8>,
    length: Int,
    offset: Int
  ) {
    let rawParent = UnsafeMutableRawPointer(parent)
    if containerParent != rawParent || containerData != data || containerLength != length
      || offset < lastOffset
    {
      containerParent = rawParent
      containerData = data
      containerLength = length
      delimiterTracker.reset()
      bracketIndex.reset()
    }
    lastOffset = offset
  }

  func isLinkOrImageStart(
    at bracketPos: Int,
    isImage: Bool,
    in bytes: UnsafeBufferPointer<UInt8>,
    refmap: UnsafeMutablePointer<cmark_map>?
  ) -> Bool {
    bracketIndex.isLinkOrImageStart(
      at: bracketPos, isImage: isImage, in: bytes, refmap: refmap, refLabels: &refLabels)
  }
}

enum MarkdownBareURL {
  static func withSyntaxExtension<R>(
    for schemes: LinkDetector.Schemes,
    _ body: (UnsafeMutablePointer<cmark_syntax_extension>?) -> R
  ) -> R {
    guard !schemes.isEmpty, let ext = cmark_syntax_extension_new("orbe_bare_url") else {
      return body(nil)
    }
    let context = BareURLContext(schemes: schemes)
    cmark_syntax_extension_set_match_inline_func(ext, matchBareURL)
    cmark_syntax_extension_set_private(
      ext, Unmanaged.passRetained(context).toOpaque(), freeBareURLContext)
    let mem = cmark_get_default_mem_allocator()
    let colon = UnsafeMutableRawPointer(bitPattern: Int(UInt8(ascii: ":")))
    let chars = cmark_llist_append(mem, nil, colon)
    cmark_syntax_extension_set_special_inline_chars(ext, chars)
    defer { cmark_syntax_extension_free(mem, ext) }
    return body(ext)
  }
}

private let freeBareURLContext: cmark_free_func = { _, ptr in
  guard let ptr else { return }
  Unmanaged<BareURLContext>.fromOpaque(ptr).release()
}

private let matchBareURL: cmark_match_inline_func = { ext, parser, parent, char, inline in
  guard char == UInt8(ascii: ":"),
    let ext, let parser, let parent, let inline,
    let priv = cmark_syntax_extension_get_private(ext),
    let chunk = cmark_inline_parser_get_chunk(inline),
    let base = chunk.pointee.data
  else { return nil }

  let context = Unmanaged<BareURLContext>.fromOpaque(priv).takeUnretainedValue()
  let length = Int(chunk.pointee.len)
  let offset = Int(cmark_inline_parser_get_offset(inline))
  guard offset > 0, offset < length else { return nil }

  let bytes = UnsafeBufferPointer(start: base, count: length)
  guard let matched = matchedScheme(in: bytes, colonAt: offset, schemes: context.schemes),
    matched.bodyStart < length,
    precedingTextMatchesScheme(
      parent: parent, base: base, schemeStart: matched.start, colonAt: offset)
  else { return nil }

  context.prepare(parent: parent, data: base, length: length, offset: offset)
  context.delimiterTracker.sync(lastDelimiter: cmark_inline_parser_get_last_delimiter(inline))

  let hasEscape = scanBareURLBody(
    in: bytes, from: matched.bodyStart, parser: parser, context: context)
  trimTrailingAtoms(&context.atoms, in: bytes)
  guard
    let candidate = buildValidatedCandidate(
      in: bytes, matched: matched, atoms: context.atoms, hasEscape: hasEscape)
  else { return nil }

  let schemeLength = offset - matched.start
  let line = cmark_inline_parser_get_line(inline)
  let startColumn = cmark_inline_parser_get_column(inline) - Int32(schemeLength)

  cmark_node_unput(parent, Int32(schemeLength))
  cmark_inline_parser_set_offset(inline, Int32(candidate.rawEnd))

  guard let node = cmark_node_new_with_mem(CMARK_NODE_CUSTOM_INLINE, cmark_node_mem(parent)) else {
    return nil
  }
  _ = candidate.text.withCString { cmark_node_set_on_enter(node, $0) }
  node.pointee.start_line = line
  node.pointee.end_line = line
  node.pointee.start_column = max(1, startColumn)
  node.pointee.end_column = max(
    node.pointee.start_column, cmark_inline_parser_get_column(inline) - 1)
  return node
}

private struct MatchedScheme {
  let start: Int
  let bodyStart: Int
  let kind: LinkDetector.SchemeKind
}

private func matchedScheme(
  in bytes: UnsafeBufferPointer<UInt8>,
  colonAt offset: Int,
  schemes: LinkDetector.Schemes
) -> MatchedScheme? {
  let hasAuthority =
    offset + 2 < bytes.count
    && bytes[offset + 1] == UInt8(ascii: "/")
    && bytes[offset + 2] == UInt8(ascii: "/")
  if schemes.contains(.web), hasAuthority {
    if let start = matchPrecedingASCII("https", in: bytes, before: offset) {
      return MatchedScheme(start: start, bodyStart: offset + 3, kind: .web)
    }
    if let start = matchPrecedingASCII("http", in: bytes, before: offset) {
      return MatchedScheme(start: start, bodyStart: offset + 3, kind: .web)
    }
  }
  if schemes.contains(.mailto),
    let start = matchPrecedingASCII("mailto", in: bytes, before: offset)
  {
    return MatchedScheme(start: start, bodyStart: offset + 1, kind: .mailto)
  }
  if schemes.contains(.file), hasAuthority,
    let start = matchPrecedingASCII("file", in: bytes, before: offset, caseSensitive: true)
  {
    return MatchedScheme(start: start, bodyStart: offset + 3, kind: .file)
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
  if start > 0, LinkDetector.isSchemeByte(bytes[start - 1]) { return nil }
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

private func trimTrailingAtoms(_ atoms: inout [URLAtom], in bytes: UnsafeBufferPointer<UInt8>) {
  while let last = atoms.last {
    if !last.isEscaped, last.scalar == ";",
      let entityStart = trailingHTMLEntityAtomIndex(in: atoms, bytes: bytes)
    {
      atoms.removeSubrange(entityStart...)
    } else if LinkDetector.isTrailingPunctuation(last.scalar) {
      atoms.removeLast()
    } else if !last.isEscaped, last.scalar == "*" || last.scalar == "_" || last.scalar == "~" {
      atoms.removeLast()
    } else {
      break
    }
  }
}

private func trailingHTMLEntityAtomIndex(
  in atoms: [URLAtom], bytes: UnsafeBufferPointer<UInt8>
) -> Int? {
  guard let base = bytes.baseAddress, let semicolon = atoms.last else { return nil }
  let maxEntityBytes = 33
  let minIndex = max(0, atoms.count - 1 - maxEntityBytes)
  var ampIndex: Int?
  for index in stride(from: atoms.count - 2, through: minIndex, by: -1) {
    let atom = atoms[index]
    if atom.isEscaped || atom.scalar.value >= 0x80 || atom.scalar == ";" { break }
    if atom.scalar == "&" {
      ampIndex = index
      break
    }
  }
  guard let ampIndex else { return nil }
  let payloadStart = atoms[ampIndex].rawStart + 1
  let payloadLen = semicolon.rawEnd - payloadStart
  guard payloadLen >= 2, payloadLen <= maxEntityBytes else { return nil }
  var buf = cmark_strbuf()
  cmark_strbuf_init(cmark_get_default_mem_allocator(), &buf, 8)
  defer { cmark_strbuf_free(&buf) }
  let consumed = houdini_unescape_ent(
    &buf, base.advanced(by: payloadStart), bufsize_t(payloadLen))
  return Int(consumed) == payloadLen ? ampIndex : nil
}

private func buildValidatedCandidate(
  in bytes: UnsafeBufferPointer<UInt8>,
  matched: MatchedScheme,
  atoms: [URLAtom],
  hasEscape: Bool
) -> (text: String, rawEnd: Int)? {
  guard let last = atoms.last else { return nil }
  let rawEnd = last.rawEnd
  let candidate: String
  if !hasEscape {
    guard let decoded = String(bytes: bytes[matched.start..<rawEnd], encoding: .utf8) else {
      return nil
    }
    candidate = decoded
  } else {
    guard var result = String(bytes: bytes[matched.start..<matched.bodyStart], encoding: .utf8)
    else { return nil }
    result.unicodeScalars.reserveCapacity(result.unicodeScalars.count + atoms.count)
    for atom in atoms {
      result.unicodeScalars.append(atom.scalar)
    }
    candidate = result
  }
  let schemeLength = matched.bodyStart - matched.start
  let bodyStartIndex = candidate.utf8.index(candidate.startIndex, offsetBy: schemeLength)
  guard LinkDetector.isValidURL(candidate, bodyStart: bodyStartIndex, kind: matched.kind) else {
    return nil
  }
  return (candidate, rawEnd)
}
