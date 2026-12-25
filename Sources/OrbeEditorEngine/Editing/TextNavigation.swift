import CoreFoundation
import Foundation
import OrbeEditorCore

extension TextRope {
  private static let clusterWindow = 64

  func unit(at offset: Int) -> UInt16? {
    guard offset >= 0, offset < length else { return nil }
    return units(in: NSRange(location: offset, length: 1)).first
  }

  func grapheme(containing offset: Int) -> NSRange {
    let range = Grapheme.cluster(
      containing: offset, count: length, unit: { unit(at: $0) ?? 0 },
      units: { units(in: NSRange($0)) })
    return NSRange(range)
  }

  private func composedCharacter(containing offset: Int) -> NSRange {
    guard offset >= 0, offset < length else { return NSRange(location: offset, length: 0) }
    let start = max(0, offset - Self.clusterWindow)
    let window = units(
      in: NSRange(location: start, length: min(length, offset + Self.clusterWindow) - start))
    let range = window.withUnsafeBufferPointer { buffer in
      let string = CFStringCreateWithCharactersNoCopy(
        nil, buffer.baseAddress, buffer.count, kCFAllocatorNull)!
      return CFStringGetRangeOfComposedCharactersAtIndex(string, offset - start)
    }
    var result = NSRange(location: start + range.location, length: range.length)
    if unit(at: result.location) == 0x0A, unit(at: result.location - 1) == 0x0D {
      result = NSRange(location: result.location - 1, length: result.length + 1)
    } else if unit(at: NSMaxRange(result) - 1) == 0x0D, unit(at: NSMaxRange(result)) == 0x0A {
      result.length += 1
    }
    return result
  }

  func nextBoundary(after offset: Int) -> Int {
    offset >= length ? length : NSMaxRange(grapheme(containing: offset))
  }

  func previousBoundary(before offset: Int) -> Int {
    offset <= 0 ? 0 : grapheme(containing: offset - 1).location
  }

  func backwardDeletionStart(before offset: Int) -> Int {
    guard offset > 0 else { return 0 }
    let cluster = composedCharacter(containing: offset - 1)
    let units = units(in: NSRange(location: cluster.location, length: offset - cluster.location))
    var start = offset
    for scalar in String(decoding: units, as: UTF16.self).unicodeScalars.reversed() {
      start -= scalar.utf16.count
      if Self.isHangul(scalar) { return cluster.location }
      if Self.isArmenianToLimbu(scalar) { return start }
      if !Self.extendsBackward(scalar) { return cluster.location }
    }
    return cluster.location
  }

  private static func isArmenianToLimbu(_ scalar: Unicode.Scalar) -> Bool {
    (0x0530..<0x1950).contains(scalar.value)
  }

  private static func isHangul(_ scalar: Unicode.Scalar) -> Bool {
    (0x1100...0x11FF).contains(scalar.value) || (0xAC00...0xD7A3).contains(scalar.value)
  }

  private static func extendsBackward(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .nonspacingMark, .spacingMark, .enclosingMark: return true
    default: break
    }
    let value = scalar.value
    return (0x1F3FB...0x1F3FF).contains(value) || (0xE0020...0xE007F).contains(value)
      || value == 0xFF9E || value == 0xFF9F || value & 0x1F_FFF0 == 0xF870
  }
}
