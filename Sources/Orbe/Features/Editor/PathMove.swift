import Foundation

/// 改名で、どのパスがどこへ移るか。パスは絶対パス（ディスクの綴り）で、ツリーと検索へは根からの相対に直して渡す。
struct PathMove: Equatable {
  let from: String
  let to: String
  /// 大文字と小文字だけが違うパスが、同じ場所を指すボリュームか。
  private let ignoresCase: Bool

  /// `path` の項目の名前を、同じフォルダの中で `name` に変える。
  init(renaming path: String, to name: String) {
    from = Self.itemPath(path)
    let parent = (from as NSString).deletingLastPathComponent
    to = (parent as NSString).appendingPathComponent(name)
    let volume = try? URL(fileURLWithPath: parent).resourceValues(
      forKeys: [.volumeSupportsCaseSensitiveNamesKey])
    ignoresCase = volume?.volumeSupportsCaseSensitiveNames == false
  }

  private init(from: String, to: String, ignoresCase: Bool) {
    self.from = from
    self.to = to
    self.ignoresCase = ignoresCase
  }

  /// ディスクの項目 `path` そのものを指す正準形。シンボリックリンクはリンク自体を指すので、親までを解く。
  static func itemPath(_ path: String) -> String {
    guard (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil else {
      return GitWorktreeRoot.normalizedPath(evenIfMissing: path)
    }
    let parent = GitWorktreeRoot.normalizedPath((path as NSString).deletingLastPathComponent)
    return (parent as NSString).appendingPathComponent((path as NSString).lastPathComponent)
  }

  /// `path` の移った先（移るもの自身でも、その中でもなければ nil）。
  func destination(of path: String) -> String? {
    guard path == from || path.hasPrefix(from + "/") else { return nil }
    return to + path.dropFirst(from.count)
  }

  /// 根 `root` からの相対パスに直した形（移るものが根の外なら nil）。
  func relative(to root: String) -> PathMove? {
    let prefix = root + "/"
    guard from.hasPrefix(prefix), to.hasPrefix(prefix) else { return nil }
    return PathMove(
      from: String(from.dropFirst(prefix.count)), to: String(to.dropFirst(prefix.count)),
      ignoresCase: ignoresCase)
  }

  /// 2 つのパスが同じ場所を指すか。
  func isSamePlace(_ lhs: String, _ rhs: String) -> Bool {
    ignoresCase ? lhs.caseInsensitiveCompare(rhs) == .orderedSame : lhs == rhs
  }
}
