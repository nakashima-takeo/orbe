import Foundation

/// cwd が属する git worktree ルートを、`.git`（ディレクトリでも file でも＝linked worktree は file）を
/// 親方向へ探して同期で求める（ルートが checkout しているブランチも同じく `.git` から読む）。サブプロセスを
/// 使わない（OSC 7 はプロンプトごとに届く）。
enum GitWorktreeRoot {
  /// 比較用の正準形（standardizingPath → resolvingSymlinksInPath）。symlink を解いたうえで先頭の
  /// `/private` を畳むので、返るのは実パスではなく短縮形（`/private/tmp` → `/tmp`）。OSC 7 の論理パス・
  /// 復元 cwd・`git worktree list` のパスを同じ土俵に乗せる唯一の実装（macOS では `/tmp` `/var` が symlink）。
  /// symlink を解くのも `/private` を畳むのも**パス全体が実在するときだけ**効く——どこかが不在のパスは、
  /// 実在する祖先の symlink も先頭の `/private` も残る（→ `normalizedPath(evenIfMissing:)`）。
  static func normalizedPath(_ path: String) -> String {
    ((path as NSString).standardizingPath as NSString).resolvingSymlinksInPath
  }

  /// 不在でありうるパスの正準形。実在する祖先までを `normalizedPath` で解き、まだ無い・もう無い末尾はそのまま足す——
  /// これから作る場所や消えた場所も、実在するパスの正準形と同じ土俵で比べられる。末尾の長さには限りが無い（文書に書かれた
  /// 行き先など）ので、上から辿って最初に無い段で止める。
  static func normalizedPath(evenIfMissing path: String) -> String {
    var existing = ""
    var missing = (path as NSString).pathComponents[...]
    while let component = missing.first {
      let next = (existing as NSString).appendingPathComponent(component)
      guard FileManager.default.fileExists(atPath: next) else { break }
      existing = next
      missing = missing.dropFirst()
    }
    return (normalizedPath(existing) as NSString)
      .appendingPathComponent(missing.joined(separator: "/"))
  }

  /// パスが属する根。「それを含む worktree のルート、git の外なら正規化したそのパス」の規則の唯一の置き場。
  /// タブの連（`WorkspaceTab.groupKey`）とエディターの根（文書の結線が属する根のサービス）が同じこの値で比べる。
  static func root(of path: String) -> String {
    locate(cwd: path) ?? normalizedPath(path)
  }

  /// 正規化した cwd から自身を含めて `/` まで上へ辿り、最初に `.git` を持つディレクトリ（正準形）。
  /// 無ければ nil。存在しないパス（消えた worktree）は `.git` が見つからないまま祖先へ上がるだけ——
  /// cwd が不在だと入口の正規化は効かないので、見つけたルートを改めて正準化して返す（`.git` が
  /// 見えた時点でそのディレクトリは実在する）。
  static func locate(cwd: String) -> String? {
    var dir = normalizedPath(cwd)
    while true {
      if FileManager.default.fileExists(atPath: (dir as NSString).appendingPathComponent(".git")) {
        return normalizedPath(dir)
      }
      let parent = (dir as NSString).deletingLastPathComponent
      guard parent != dir else { return nil }
      dir = parent
    }
  }

  /// worktree のルートが今 checkout しているブランチの名前。gitdir の HEAD を同期で読む——サブプロセスを
  /// 使わない（chrome の更新ごとに読む）。detached・git の外・HEAD をファイルから読めないとき（reftable の
  /// リポジトリの HEAD は `refs/heads/.invalid` を指す互換の置き物で、ブランチは ref の表にある）は nil
  /// （ブランチ不明）。
  static func branch(at root: String) -> String? {
    let prefix = "ref: refs/heads/"
    guard let gitDir = GitWorktreeOperationProbe.gitDir(worktreeAt: root),
      let head = GitWorktreeOperationProbe.readSmallRegularFile(
        atPath: (gitDir as NSString).appendingPathComponent("HEAD")),
      let line = head.split(whereSeparator: \.isNewline).first, line.hasPrefix(prefix)
    else { return nil }
    let name = String(line.dropFirst(prefix.count))
    // `.` で始まる段を持つ名前は、ブランチ名として不正（reftable の置き物の `.invalid` を含む）。
    guard !name.isEmpty, !name.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else {
      return nil
    }
    return name
  }
}
