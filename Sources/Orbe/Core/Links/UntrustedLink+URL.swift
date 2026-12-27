import Foundation

extension UntrustedLink {
  enum DecodedFileURLPath: Equatable {
    case valid(String)
    case unsafeCharacters
    case malformed
  }

  static func parseURL(_ raw: String) -> URL? {
    if let strict = URL(string: raw, encodingInvalidCharacters: false) {
      return strict
    }
    return percentEncodedNonAuthority(raw).flatMap { URL(string: $0) }
  }

  private static func containsPercentEncodedNUL(_ encodedPath: String) -> Bool {
    let bytes = Array(encodedPath.utf8)
    var index = 0
    while index < bytes.count {
      if bytes[index] == 0x25, index + 2 < bytes.count,
        isASCIIHex(bytes[index + 1]), isASCIIHex(bytes[index + 2])
      {
        if bytes[index + 1] == 0x30, bytes[index + 2] == 0x30 { return true }
        index += 3
      } else {
        index += 1
      }
    }
    return false
  }

  static func decodeFileURLPath(
    _ url: URL,
    preservingDirectorySlash: Bool = false,
    allowsTrailingEncodedTab: Bool = false
  ) -> DecodedFileURLPath {
    if containsPercentEncodedNUL(url.path(percentEncoded: true)) {
      return .unsafeCharacters
    }
    let rawPath = url.path
    guard !rawPath.isEmpty else { return .malformed }
    var checked = rawPath.unicodeScalars[...]
    if allowsTrailingEncodedTab {
      while checked.last == "\t" {
        checked.removeLast()
      }
    }
    guard !checked.contains(where: isUnsafeCharacter) else { return .unsafeCharacters }
    let path =
      preservingDirectorySlash && url.hasDirectoryPath && !rawPath.hasSuffix("/")
      ? rawPath + "/"
      : rawPath
    return .valid(path)
  }

  private static func percentEncodedNonAuthority(_ raw: String) -> String? {
    let bytes = Array(raw.utf8)
    guard let first = bytes.first, isASCIILetter(first),
      let colon = bytes.firstIndex(of: 0x3A),
      bytes[..<colon].allSatisfy(isSchemeByte)
    else {
      return raw
    }
    var start = colon + 1
    if start + 1 < bytes.count, bytes[start] == 0x2F, bytes[start + 1] == 0x2F {
      start += 2
      while start < bytes.count,
        bytes[start] != 0x2F && bytes[start] != 0x3F && bytes[start] != 0x23
      {
        start += 1
      }
    }
    guard start < bytes.count else { return raw }
    return encodeComponents(bytes, from: start)
  }

  private static func encodeComponents(_ bytes: [UInt8], from start: Int) -> String? {
    enum Section { case path, query, fragment }
    var out: [UInt8] = []
    out.reserveCapacity(bytes.count + 16)
    out.append(contentsOf: bytes[..<start])

    var section: Section = .path
    var index = start
    while index < bytes.count {
      let byte = bytes[index]
      if byte == 0x3F, section == .path {
        section = .query
        out.append(byte)
        index += 1
      } else if byte == 0x23, section != .fragment {
        section = .fragment
        out.append(byte)
        index += 1
      } else if byte == 0x25, index + 2 < bytes.count,
        isASCIIHex(bytes[index + 1]), isASCIIHex(bytes[index + 2])
      {
        out.append(byte)
        out.append(bytes[index + 1])
        out.append(bytes[index + 2])
        index += 3
      } else if isAllowedComponentByte(byte, inPath: section == .path) {
        out.append(byte)
        index += 1
      } else {
        out.append(0x25)
        out.append(hexDigits[Int(byte >> 4)])
        out.append(hexDigits[Int(byte & 0x0F)])
        index += 1
      }
    }
    return String(bytes: out, encoding: .utf8)
  }

  private static let hexDigits: [UInt8] = Array("0123456789ABCDEF".utf8)

  private static func isASCIILetter(_ byte: UInt8) -> Bool {
    (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
  }

  private static func isSchemeByte(_ byte: UInt8) -> Bool {
    isASCIILetter(byte) || (byte >= 0x30 && byte <= 0x39)
      || byte == 0x2B || byte == 0x2D || byte == 0x2E
  }

  private static func isASCIIHex(_ byte: UInt8) -> Bool {
    (byte >= 0x30 && byte <= 0x39)
      || (byte >= 0x41 && byte <= 0x46)
      || (byte >= 0x61 && byte <= 0x66)
  }

  private static func isAllowedComponentByte(_ byte: UInt8, inPath: Bool) -> Bool {
    switch byte {
    case 0x30...0x39, 0x41...0x5A, 0x61...0x7A,
      0x2D, 0x2E, 0x5F, 0x7E,
      0x21, 0x24, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x2B, 0x2C, 0x3B, 0x3D,
      0x3A, 0x40, 0x2F:
      return true
    case 0x3F:
      return !inPath
    default:
      return false
    }
  }
}
