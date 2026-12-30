import Foundation

enum HarnessPluginNaming {
  private static let fallbackIdentifier = "plugin"
  private static let symbols: Set<UInt8> = [UInt8(ascii: "-"), UInt8(ascii: "_")]

  static func identifier(from candidates: [String], isTaken: (String) -> Bool) -> String {
    let base = candidates.lazy.compactMap(normalizedIdentifier).first ?? fallbackIdentifier
    return available(base, maxLength: HarnessIdentifier.maxSegmentBytes, isTaken: isTaken)
  }

  static func available(
    _ base: String, maxLength: Int, isTaken: (String) -> Bool
  ) -> String {
    let head = String(base.prefix(maxLength))
    guard isTaken(head) else { return head }
    var number = 2
    while true {
      let suffix = "-\(number)"
      let candidate = "\(base.prefix(maxLength - suffix.count))\(suffix)"
      guard isTaken(candidate) else { return candidate }
      number += 1
    }
  }

  private static func normalizedIdentifier(_ candidate: String) -> String? {
    if HarnessIdentifier.isValidPluginName(candidate) { return candidate }
    var bytes: [UInt8] = []
    for byte in candidate.utf8 {
      switch byte {
      case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
        UInt8(ascii: "_"):
        bytes.append(byte)
      case UInt8(ascii: "A")...UInt8(ascii: "Z"):
        bytes.append(byte + 0x20)
      default:
        if bytes.last != UInt8(ascii: "-") { bytes.append(UInt8(ascii: "-")) }
      }
    }
    let head = bytes.drop(while: symbols.contains).prefix(HarnessIdentifier.maxSegmentBytes)
    guard let end = head.lastIndex(where: { !symbols.contains($0) }) else { return nil }
    return String(validating: head[...end], as: UTF8.self)
  }
}
