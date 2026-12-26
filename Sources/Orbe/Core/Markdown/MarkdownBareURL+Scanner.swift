import Foundation
import OrbeEditorCore
import cmark_gfm

private struct BracketDepth {
  var paren = 0
  var square = 0
  var curly = 0

  mutating func consume(_ byte: UInt8) -> Bool {
    switch byte {
    case 0x28: paren += 1
    case 0x29:
      guard paren > 0 else { return false }
      paren -= 1
    case 0x5B: square += 1
    case 0x5D:
      guard square > 0 else { return false }
      square -= 1
    case 0x7B: curly += 1
    case 0x7D:
      guard curly > 0 else { return false }
      curly -= 1
    default: break
    }
    return true
  }
}

func scanBareURLBody(
  in bytes: UnsafeBufferPointer<UInt8>,
  from bodyStart: Int,
  parser: UnsafeMutablePointer<cmark_parser>,
  context: BareURLContext
) -> Bool {
  context.atoms.removeAll(keepingCapacity: true)
  var depth = BracketDepth()
  var hasEscape = false
  var cursor = bodyStart
  while cursor < bytes.count {
    let byte = bytes[cursor]
    if byte == 0x5C {
      guard consumeBackslash(in: bytes, cursor: &cursor, depth: &depth, atoms: &context.atoms)
      else { break }
      if context.atoms.last?.isEscaped == true { hasEscape = true }
    } else if isAdjacentLinkOrImage(byte, at: cursor, in: bytes, parser: parser, context: context) {
      break
    } else if byte == 0x2A || byte == 0x5F || byte == 0x7E {
      guard consumeDelimiterRun(byte, in: bytes, cursor: &cursor, parser: parser, context: context)
      else { break }
    } else if byte < 0x80 {
      guard consumeASCII(byte, cursor: &cursor, depth: &depth, atoms: &context.atoms) else {
        break
      }
    } else {
      guard consumeNonASCII(in: bytes, cursor: &cursor, atoms: &context.atoms) else { break }
    }
  }
  return hasEscape
}

private func isAdjacentLinkOrImage(
  _ byte: UInt8,
  at cursor: Int,
  in bytes: UnsafeBufferPointer<UInt8>,
  parser: UnsafeMutablePointer<cmark_parser>,
  context: BareURLContext
) -> Bool {
  if byte == 0x21, cursor + 1 < bytes.count, bytes[cursor + 1] == 0x5B,
    !(cursor + 2 < bytes.count && bytes[cursor + 2] == 0x5E)
  {
    return context.isLinkOrImageStart(
      at: cursor + 1, isImage: true, in: bytes, refmap: parser.pointee.refmap)
  }
  if byte == 0x5B {
    return context.isLinkOrImageStart(
      at: cursor, isImage: false, in: bytes, refmap: parser.pointee.refmap)
  }
  return false
}

private func consumeASCII(
  _ byte: UInt8,
  cursor: inout Int,
  depth: inout BracketDepth,
  atoms: inout [URLAtom]
) -> Bool {
  let scalar = Unicode.Scalar(byte)
  guard !LinkDetector.isTerminator(scalar), depth.consume(byte) else { return false }
  atoms.append(URLAtom(rawStart: cursor, rawEnd: cursor + 1, scalar: scalar, isEscaped: false))
  cursor += 1
  return true
}

private func consumeNonASCII(
  in bytes: UnsafeBufferPointer<UInt8>,
  cursor: inout Int,
  atoms: inout [URLAtom]
) -> Bool {
  guard let base = bytes.baseAddress else { return false }
  var codepoint: Int32 = 0
  let step = Int(
    cmark_utf8proc_iterate(base.advanced(by: cursor), bufsize_t(bytes.count - cursor), &codepoint))
  guard step > 0, codepoint >= 0, let scalar = Unicode.Scalar(UInt32(codepoint)),
    !(atoms.isEmpty && scalar.properties.isGraphemeExtend),
    !LinkDetector.isTerminator(scalar)
  else { return false }
  atoms.append(URLAtom(rawStart: cursor, rawEnd: cursor + step, scalar: scalar, isEscaped: false))
  cursor += step
  return true
}

private func consumeBackslash(
  in bytes: UnsafeBufferPointer<UInt8>,
  cursor: inout Int,
  depth: inout BracketDepth,
  atoms: inout [URLAtom]
) -> Bool {
  if cursor + 1 < bytes.count {
    let next = bytes[cursor + 1]
    if next == 0x0A || next == 0x0D { return false }
    if cmark_ispunct(CChar(bitPattern: next)) != 0 {
      let scalar = Unicode.Scalar(next)
      guard !LinkDetector.isTerminator(scalar), depth.consume(next) else { return false }
      atoms.append(URLAtom(rawStart: cursor, rawEnd: cursor + 2, scalar: scalar, isEscaped: true))
      cursor += 2
      return true
    }
  }
  atoms.append(
    URLAtom(rawStart: cursor, rawEnd: cursor + 1, scalar: Unicode.Scalar(0x5C), isEscaped: false))
  cursor += 1
  return true
}

private func consumeDelimiterRun(
  _ delimByte: UInt8,
  in bytes: UnsafeBufferPointer<UInt8>,
  cursor: inout Int,
  parser: UnsafeMutablePointer<cmark_parser>,
  context: BareURLContext
) -> Bool {
  var runEnd = cursor
  while runEnd < bytes.count, bytes[runEnd] == delimByte {
    runEnd += 1
  }
  if context.delimiterTracker.hasOpenDelimiter(for: delimByte) {
    let (canOpen, canClose) = delimiterFlanking(
      delimByte, start: cursor, end: runEnd, in: bytes, parser: parser)
    if context.delimiterTracker.canCloseOpenDelimiter(
      char: delimByte, runLength: runEnd - cursor, canOpen: canOpen, canClose: canClose)
    {
      return false
    }
  }
  let scalar = Unicode.Scalar(delimByte)
  for pos in cursor..<runEnd {
    context.atoms.append(URLAtom(rawStart: pos, rawEnd: pos + 1, scalar: scalar, isEscaped: false))
  }
  cursor = runEnd
  return true
}

private func delimiterFlanking(
  _ delimByte: UInt8,
  start: Int,
  end: Int,
  in bytes: UnsafeBufferPointer<UInt8>,
  parser: UnsafeMutablePointer<cmark_parser>
) -> (canOpen: Bool, canClose: Bool) {
  let skipChars = delimByte == 0x7E ? nil : parser.pointee.skip_chars
  let beforeChar = flankingCharBefore(start, in: bytes, skipChars: skipChars)
  let afterChar = flankingCharAfter(end, in: bytes, skipChars: skipChars)
  let spaceBefore = cmark_utf8proc_is_space(beforeChar) != 0
  let spaceAfter = cmark_utf8proc_is_space(afterChar) != 0
  let punctBefore = cmark_utf8proc_is_punctuation(beforeChar) != 0
  let punctAfter = cmark_utf8proc_is_punctuation(afterChar) != 0
  let leftFlanking = !spaceAfter && (!punctAfter || spaceBefore || punctBefore)
  let rightFlanking = !spaceBefore && (!punctBefore || spaceAfter || punctAfter)
  if delimByte == 0x5F {
    return (
      leftFlanking && (!rightFlanking || punctBefore),
      rightFlanking && (!leftFlanking || punctAfter)
    )
  }
  return (leftFlanking, rightFlanking)
}

private func flankingCharBefore(
  _ start: Int,
  in bytes: UnsafeBufferPointer<UInt8>,
  skipChars: UnsafeMutablePointer<Int8>?
) -> Int32 {
  guard start > 0, let base = bytes.baseAddress else { return 10 }
  var pos = start - 1
  while pos > 0,
    (bytes[pos] >> 6) == 2 || (skipChars.map { $0[Int(bytes[pos])] != 0 } ?? false)
  {
    pos -= 1
  }
  var codepoint: Int32 = 10
  let len = cmark_utf8proc_iterate(base.advanced(by: pos), bufsize_t(start - pos), &codepoint)
  if len < 0 || (codepoint < 256 && codepoint >= 0 && (skipChars?[Int(codepoint)] ?? 0) != 0) {
    return 10
  }
  return codepoint
}

private func flankingCharAfter(
  _ end: Int,
  in bytes: UnsafeBufferPointer<UInt8>,
  skipChars: UnsafeMutablePointer<Int8>?
) -> Int32 {
  guard end < bytes.count, let base = bytes.baseAddress else { return 10 }
  var pos = end
  if let skipChars {
    while pos < bytes.count, skipChars[Int(bytes[pos])] != 0 {
      pos += 1
    }
  }
  guard pos < bytes.count else { return 10 }
  var codepoint: Int32 = 10
  let len = cmark_utf8proc_iterate(
    base.advanced(by: pos), bufsize_t(bytes.count - pos), &codepoint)
  if len < 0 || (codepoint < 256 && codepoint >= 0 && (skipChars?[Int(codepoint)] ?? 0) != 0) {
    return 10
  }
  return codepoint
}
