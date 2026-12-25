import Foundation

struct GitPathSpelling: Equatable, Sendable {
  let ignoresCase: Bool

  static let exact = GitPathSpelling(ignoresCase: false)

  func key(_ path: String) -> String {
    guard ignoresCase else { return path }
    let composed = path.precomposedStringWithCanonicalMapping
    guard composed.utf8.contains(where: Self.isUppercase) else { return composed }
    let folded = composed.utf8.map { Self.isUppercase($0) ? $0 | 0x20 : $0 }
    // swiftlint:disable:next optional_data_string_conversion
    return String(decoding: folded, as: UTF8.self)
  }

  func folded(_ paths: some Sequence<String>) -> [String: String] {
    guard ignoresCase else { return [:] }
    return Dictionary(paths.map { (key($0), $0) }, uniquingKeysWith: min)
  }

  func gitPath<Value>(
    of path: String, in table: [String: Value], folded: [String: String]
  ) -> String? {
    if table[path] != nil { return path }
    return ignoresCase ? folded[key(path)] : nil
  }

  private static func isUppercase(_ byte: UInt8) -> Bool {
    (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
  }
}
