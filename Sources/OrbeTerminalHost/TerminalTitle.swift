import Foundation
import OrbeTerminalCore

struct TerminalTitle {
  private static let byteLimit = 256

  private(set) var isSetByProgram = false

  mutating func report(title: [UInt8], workingDirectory: [UInt8]) -> String? {
    guard let shown = Self.shown(title) else { return nil }
    isSetByProgram = !title.isEmpty
    return isSetByProgram ? shown : Self.shown(workingDirectory) ?? ""
  }

  func report(workingDirectory: [UInt8]) -> String? {
    isSetByProgram ? nil : Self.shown(workingDirectory)
  }

  private static func shown(_ bytes: [UInt8]) -> String? {
    bytes.count < byteLimit ? String(repairing: bytes) : nil
  }
}

enum WorkingDirectoryURL {
  static func make(path: String) -> String? {
    guard path.hasPrefix("/") else { return nil }
    return path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed).map {
      "file://localhost\($0)"
    }
  }

  // 空は、プログラムが知らせを取り消したことを表す。
  static func path(of url: [UInt8]) -> [UInt8]? {
    let path = decodedPath(of: url)
    return path.isEmpty || ReportedFolder.isUsable(String(repairing: path)) ? path : nil
  }

  private static func decodedPath(of url: [UInt8]) -> [UInt8] {
    let rawScheme = Array("kitty-shell-cwd://".utf8)
    let encodedScheme = Array("file://".utf8)
    if url.starts(with: rawScheme) { return Array(afterHost(url.dropFirst(rawScheme.count))) }
    let path = afterHost(url.dropFirst(encodedScheme.count)).prefix { !"?#".utf8.contains($0) }
    return percentDecoded(path)
  }

  private static func afterHost(_ rest: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
    rest.drop { !"/?#".utf8.contains($0) }
  }

  private static func percentDecoded(_ encoded: ArraySlice<UInt8>) -> [UInt8] {
    var decoded: [UInt8] = []
    var rest = encoded
    while let byte = rest.popFirst() {
      // ghostty の復号（Zig の std.Uri）と同じく、16 進数の先頭の符号も受け付ける。
      let digits = rest.prefix(2)
      if byte == UInt8(ascii: "%"), digits.count == 2,
        let value = String(bytes: digits, encoding: .utf8).flatMap({ UInt8($0, radix: 16) })
      {
        decoded.append(value)
        rest.removeFirst(2)
      } else {
        decoded.append(byte)
      }
    }
    return decoded
  }
}

extension String {
  init(repairing bytes: [UInt8]) {
    self.init(decoding: bytes, as: UTF8.self)
  }
}
