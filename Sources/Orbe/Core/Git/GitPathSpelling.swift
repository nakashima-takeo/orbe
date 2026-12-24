import Foundation

/// ディスクの綴りと git の綴りの突き合わせの規則。大文字と小文字を区別しないリポジトリ（`core.ignorecase`）では、名前の大文字と
/// 小文字だけを変えても、git は前の綴りのまま同じファイルとして扱う。
struct GitPathSpelling: Equatable, Sendable {
  /// 大文字と小文字を同じとみなすか。範囲は git と同じく ASCII。
  let ignoresCase: Bool

  /// 綴りの一致だけを見る規則。
  static let exact = GitPathSpelling(ignoresCase: false)

  /// 同じファイルを指す綴りどうしで同じになる鍵。git と同じく、NFC に揃えてから ASCII の大文字と小文字を畳む。
  func key(_ path: String) -> String {
    guard ignoresCase else { return path }
    let composed = path.precomposedStringWithCanonicalMapping
    guard composed.utf8.contains(where: Self.isUppercase) else { return composed }
    let folded = composed.utf8.map { Self.isUppercase($0) ? $0 | 0x20 : $0 }
    // swiftlint:disable:next optional_data_string_conversion
    return String(decoding: folded, as: UTF8.self)
  }

  /// git の綴り `paths` を鍵で引く表。綴りの一致だけを見る規則では空。
  func folded(_ paths: some Sequence<String>) -> [String: String] {
    guard ignoresCase else { return [:] }
    return Dictionary(paths.map { (key($0), $0) }, uniquingKeysWith: min)
  }

  /// ディスクの綴り `path` が指す、`table`（鍵は git の綴り）の項目の git の綴り。一致する綴りがあれば必ずそれで、無いときだけ
  /// `folded`（→ `folded(_:)`）から採る。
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
