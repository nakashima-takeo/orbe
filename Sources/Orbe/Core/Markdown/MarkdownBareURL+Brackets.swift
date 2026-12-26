import Foundation
import cmark_gfm

struct BracketLinkIndex {
  private struct Opener {
    let bracketPos: Int
    let isImage: Bool
    var active = true
    var bracketAfter = false
  }

  private struct ScanState {
    let bytes: UnsafeBufferPointer<UInt8>
    let refmap: UnsafeMutablePointer<cmark_map>?
    let hasRefs: Bool
    var backtickPos = Array(repeating: -1, count: 81)
    var scannedBackticks = false
    var noCloseParenAfter: Int
    var noCloseAngleDestAfter: Int
    var noCloseAngleTagAfter: Int
    var quoteLimits: [Int]

    init(bytes: UnsafeBufferPointer<UInt8>, refmap: UnsafeMutablePointer<cmark_map>?) {
      self.bytes = bytes
      self.refmap = refmap
      self.hasRefs = refmap.map { $0.pointee.size > 0 } ?? false
      self.noCloseParenAfter = bytes.count
      self.noCloseAngleDestAfter = bytes.count
      self.noCloseAngleTagAfter = bytes.count
      self.quoteLimits = [bytes.count, bytes.count, bytes.count]
    }
  }

  private enum DestinationScanResult {
    case found(Int)
    case invalid
    case reachedEOF(isAngle: Bool)
  }

  private var builtFrom: Int?
  private var validStarts: [Int: Bool] = [:]

  mutating func reset() {
    builtFrom = nil
    validStarts.removeAll(keepingCapacity: true)
  }

  mutating func isLinkOrImageStart(
    at bracketPos: Int,
    isImage: Bool,
    in bytes: UnsafeBufferPointer<UInt8>,
    refmap: UnsafeMutablePointer<cmark_map>?,
    refLabels: inout Set<String>?
  ) -> Bool {
    let scanStart = isImage ? max(0, bracketPos - 1) : bracketPos
    if builtFrom == nil || scanStart < builtFrom! {
      build(in: bytes, from: scanStart, refmap: refmap, refLabels: &refLabels)
    }
    return validStarts[bracketPos] == isImage
  }

  private mutating func build(
    in bytes: UnsafeBufferPointer<UInt8>,
    from startOffset: Int,
    refmap: UnsafeMutablePointer<cmark_map>?,
    refLabels: inout Set<String>?
  ) {
    builtFrom = startOffset
    validStarts.removeAll(keepingCapacity: true)
    var stack: [Opener] = []
    var state = ScanState(bytes: bytes, refmap: refmap)
    var i = startOffset
    while i < bytes.count {
      let b = bytes[i]
      if b == 0x5C {
        i += (i + 1 < bytes.count && cmark_ispunct(CChar(bitPattern: bytes[i + 1])) != 0) ? 2 : 1
      } else if b == 0x60 {
        i = skipCodeSpan(from: i, state: &state)
      } else if b == 0x3C {
        i = skipAngleSpan(from: i, state: &state)
      } else if b == 0x21, i + 1 < bytes.count, bytes[i + 1] == 0x5B,
        !(i + 2 < bytes.count && bytes[i + 2] == 0x5E)
      {
        if !stack.isEmpty { stack[stack.count - 1].bracketAfter = true }
        stack.append(Opener(bracketPos: i + 1, isImage: true))
        i += 2
      } else if b == 0x5B {
        if !stack.isEmpty { stack[stack.count - 1].bracketAfter = true }
        stack.append(Opener(bracketPos: i, isImage: false))
        i += 1
      } else if b == 0x5D {
        i = handleCloseBracket(
          afterClose: i + 1, stack: &stack, state: &state, refLabels: &refLabels)
      } else {
        i += 1
      }
    }
  }

  private mutating func handleCloseBracket(
    afterClose: Int,
    stack: inout [Opener],
    state: inout ScanState,
    refLabels: inout Set<String>?
  ) -> Int {
    guard let opener = stack.popLast(), opener.isImage || opener.active,
      let tailEnd = matchLinkTail(
        afterClose: afterClose, opener: opener, state: &state, refLabels: &refLabels)
    else { return afterClose }
    validStarts[opener.bracketPos] = opener.isImage
    if !opener.isImage {
      for k in stride(from: stack.count - 1, through: 0, by: -1) where !stack[k].isImage {
        if !stack[k].active { break }
        stack[k].active = false
      }
    }
    return tailEnd
  }

  private func matchLinkTail(
    afterClose: Int,
    opener: Opener,
    state: inout ScanState,
    refLabels: inout Set<String>?
  ) -> Int? {
    let bytes = state.bytes
    if afterClose < bytes.count, bytes[afterClose] == 0x28,
      let inlineEnd = scanInlineLinkTail(from: afterClose, state: &state)
    {
      return inlineEnd
    }
    guard state.hasRefs, let refmap = state.refmap else { return nil }
    if let (labelRange, labelEnd) = scanLinkLabel(in: bytes, from: afterClose) {
      let range =
        labelRange.isEmpty && !opener.bracketAfter
        ? (opener.bracketPos + 1)..<(afterClose - 1) : labelRange
      if !range.isEmpty,
        hasReference(in: bytes, range: range, refmap: refmap, refLabels: &refLabels)
      {
        return labelEnd
      }
    } else if !opener.bracketAfter {
      let range = (opener.bracketPos + 1)..<(afterClose - 1)
      if !range.isEmpty,
        hasReference(in: bytes, range: range, refmap: refmap, refLabels: &refLabels)
      {
        return afterClose
      }
    }
    return nil
  }

  private func skipCodeSpan(from start: Int, state: inout ScanState) -> Int {
    let bytes = state.bytes
    var openEnd = start
    while openEnd < bytes.count, bytes[openEnd] == 0x60 { openEnd += 1 }
    let openLen = openEnd - start
    guard openLen <= 80 else { return openEnd }
    if state.scannedBackticks && state.backtickPos[openLen] <= openEnd { return openEnd }
    var cursor = openEnd
    while cursor < bytes.count {
      while cursor < bytes.count, bytes[cursor] != 0x60 { cursor += 1 }
      if cursor >= bytes.count { break }
      let tickStart = cursor
      while cursor < bytes.count, bytes[cursor] == 0x60 { cursor += 1 }
      let tickLen = cursor - tickStart
      if tickLen <= 80 { state.backtickPos[tickLen] = tickStart }
      if tickLen == openLen { return cursor }
    }
    state.scannedBackticks = true
    return openEnd
  }

  private func skipAngleSpan(from start: Int, state: inout ScanState) -> Int {
    let bytes = state.bytes
    let next = start + 1
    guard next < bytes.count, start < state.noCloseAngleTagAfter else { return next }
    if let end = scanURIAutolink(in: bytes, from: next) { return end }
    switch scanSimpleHTMLTag(in: bytes, from: next) {
    case .found(let end): return end
    case .reachedEOF:
      state.noCloseAngleTagAfter = min(state.noCloseAngleTagAfter, start)
      return next
    case .invalid: return next
    }
  }

  private func scanInlineLinkTail(from openParen: Int, state: inout ScanState) -> Int? {
    let bytes = state.bytes
    guard openParen < state.noCloseParenAfter else { return nil }
    var pos = skipSpaces(in: bytes, from: openParen + 1)
    switch scanLinkDestination(from: pos, state: &state) {
    case .found(let urlEnd): pos = urlEnd
    case .reachedEOF(let isAngle):
      if !isAngle { state.noCloseParenAfter = min(state.noCloseParenAfter, openParen) }
      return nil
    case .invalid: return nil
    }
    let afterSpaces = skipSpaces(in: bytes, from: pos)
    if afterSpaces > pos, afterSpaces < bytes.count, bytes[afterSpaces] != 0x29,
      let titleEnd = scanLinkTitle(in: bytes, from: afterSpaces, limits: &state.quoteLimits)
    {
      pos = skipSpaces(in: bytes, from: titleEnd)
    } else {
      pos = afterSpaces
    }
    if pos < bytes.count, bytes[pos] == 0x29 { return pos + 1 }
    if pos >= bytes.count { state.noCloseParenAfter = min(state.noCloseParenAfter, openParen) }
    return nil
  }

  private func scanLinkDestination(from start: Int, state: inout ScanState) -> DestinationScanResult
  {
    let bytes = state.bytes
    guard start < bytes.count else { return .reachedEOF(isAngle: false) }
    return bytes[start] == 0x3C
      ? scanAngleDestination(in: bytes, from: start, state: &state)
      : scanBareDestination(in: bytes, from: start)
  }

  private func scanAngleDestination(
    in bytes: UnsafeBufferPointer<UInt8>, from start: Int, state: inout ScanState
  ) -> DestinationScanResult {
    guard start < state.noCloseAngleDestAfter else { return .reachedEOF(isAngle: true) }
    var i = start + 1
    while i < bytes.count {
      let b = bytes[i]
      if b == 0x3E { return .found(i + 1) }
      if b == 0x5C { i += 2 } else if b == 0x0A || b == 0x3C { return .invalid } else { i += 1 }
    }
    state.noCloseAngleDestAfter = min(state.noCloseAngleDestAfter, start)
    return .reachedEOF(isAngle: true)
  }

  private func scanBareDestination(
    in bytes: UnsafeBufferPointer<UInt8>, from start: Int
  ) -> DestinationScanResult {
    var i = start
    var parenDepth = 0
    while i < bytes.count {
      let b = bytes[i]
      if b == 0x5C, i + 1 < bytes.count, cmark_ispunct(CChar(bitPattern: bytes[i + 1])) != 0 {
        i += 2
      } else if b == 0x28 {
        parenDepth += 1
        if parenDepth > 32 { return .invalid }
        i += 1
      } else if b == 0x29 {
        if parenDepth == 0 { return .found(i) }
        parenDepth -= 1
        i += 1
      } else if cmark_isspace(CChar(bitPattern: b)) != 0 {
        return i == start ? .invalid : .found(i)
      } else {
        i += 1
      }
    }
    return .reachedEOF(isAngle: false)
  }

  private func scanLinkTitle(
    in bytes: UnsafeBufferPointer<UInt8>, from start: Int, limits: inout [Int]
  ) -> Int? {
    guard start < bytes.count else { return nil }
    let open = bytes[start]
    let slot: Int
    let close: UInt8
    switch open {
    case 0x22: (slot, close) = (0, 0x22)
    case 0x27: (slot, close) = (1, 0x27)
    case 0x28: (slot, close) = (2, 0x29)
    default: return nil
    }
    guard start < limits[slot] else { return nil }
    var i = start + 1
    while i < bytes.count {
      let b = bytes[i]
      if b == close { return i + 1 }
      if open == 0x28, b == 0x28 { return nil }
      i +=
        (b == 0x5C && i + 1 < bytes.count && cmark_ispunct(CChar(bitPattern: bytes[i + 1])) != 0)
        ? 2 : 1
    }
    limits[slot] = min(limits[slot], start)
    return nil
  }
}

private enum TagScanResult { case found(Int), invalid, reachedEOF }

private func scanURIAutolink(in bytes: UnsafeBufferPointer<UInt8>, from start: Int) -> Int? {
  guard start < bytes.count, isASCIILetter(bytes[start]) else { return nil }
  var i = start + 1
  let maxScheme = min(bytes.count, start + 32)
  while i < maxScheme, bytes[i] != 0x3A {
    let b = bytes[i]
    guard isASCIILetter(b) || (b >= 0x30 && b <= 0x39) || b == 0x2B || b == 0x2D || b == 0x2E
    else { return nil }
    i += 1
  }
  guard i < bytes.count, bytes[i] == 0x3A, i - start >= 2 else { return nil }
  i += 1
  while i < bytes.count {
    let b = bytes[i]
    if b == 0x3E { return i + 1 }
    if b <= 0x20 || b == 0x3C { return nil }
    i += 1
  }
  return nil
}

private func scanSimpleHTMLTag(
  in bytes: UnsafeBufferPointer<UInt8>, from start: Int
) -> TagScanResult {
  var i = bytes[start] == 0x2F ? start + 1 : start
  guard i < bytes.count, isASCIILetter(bytes[i]) else { return .invalid }
  while i < bytes.count {
    let b = bytes[i]
    if b == 0x3E { return .found(i + 1) }
    if b == 0x22 || b == 0x27 {
      i += 1
      while i < bytes.count, bytes[i] != b { i += 1 }
      guard i < bytes.count else { return .reachedEOF }
    } else if b == 0x3C {
      return .invalid
    }
    i += 1
  }
  return .reachedEOF
}

private func isASCIILetter(_ byte: UInt8) -> Bool {
  (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
}

private func skipSpaces(in bytes: UnsafeBufferPointer<UInt8>, from start: Int) -> Int {
  var i = start
  while i < bytes.count, cmark_isspace(CChar(bitPattern: bytes[i])) != 0 { i += 1 }
  return i
}

private func scanLinkLabel(
  in bytes: UnsafeBufferPointer<UInt8>, from start: Int
) -> (Range<Int>, Int)? {
  guard start < bytes.count, bytes[start] == 0x5B else { return nil }
  var i = start + 1
  var length = 0
  while i < bytes.count {
    let b = bytes[i]
    if b == 0x5D { return ((start + 1)..<i, i + 1) }
    if b == 0x5B { return nil }
    let step =
      (b == 0x5C && i + 1 < bytes.count && cmark_ispunct(CChar(bitPattern: bytes[i + 1])) != 0)
      ? 2 : 1
    i += step
    length += step
    if length > Int(MAX_LINK_LABEL_LENGTH) { return nil }
  }
  return nil
}

private func hasReference(
  in bytes: UnsafeBufferPointer<UInt8>,
  range: Range<Int>,
  refmap: UnsafeMutablePointer<cmark_map>,
  refLabels: inout Set<String>?
) -> Bool {
  let len = range.count
  guard len >= 1, len <= Int(MAX_LINK_LABEL_LENGTH), let base = bytes.baseAddress else {
    return false
  }
  if refLabels == nil {
    var labels = Set<String>()
    var entry = refmap.pointee.refs
    while let current = entry {
      let ref = UnsafeMutableRawPointer(current).assumingMemoryBound(to: cmark_reference.self)
      if !ref.pointee.is_attributes_reference, let cstr = current.pointee.label {
        labels.insert(String(cString: cstr))
      }
      entry = current.pointee.next
    }
    refLabels = labels
  }
  guard let labels = refLabels, !labels.isEmpty else { return false }
  var buf = cmark_strbuf()
  cmark_strbuf_init(cmark_get_default_mem_allocator(), &buf, bufsize_t(len))
  defer { cmark_strbuf_free(&buf) }
  cmark_utf8proc_case_fold(&buf, base.advanced(by: range.lowerBound), bufsize_t(len))
  cmark_strbuf_trim(&buf)
  cmark_strbuf_normalize_whitespace(&buf)
  guard buf.size > 0, let ptr = buf.ptr else { return false }
  return labels.contains(String(cString: ptr))
}
