import Foundation

/// ハーネス会話の作業場所（フッター帯左のフォルダ名・ブランチ名と、ツールチップのフルパス）。
struct HarnessWorkingLocation: Equatable, Sendable {
  /// フォルダ名（worktree ルート・git の外は末尾ディレクトリ名、ホーム直下は `~`、ルート配下は `<ルート名>/<相対パス>`）。
  let folderName: String
  /// ホームを `~` へ短縮したフルパス。
  let fullPath: String
  /// worktree が checkout しているブランチ（git の外・detached・読めないときは `nil`）。
  let branch: String?

  /// cwd から作業場所を同期で求める。`.git` と `HEAD` をファイルとして読むだけで、サブプロセスを起動しない。
  static func resolve(cwd: String, home: String = NSHomeDirectory()) -> HarnessWorkingLocation? {
    guard !cwd.isEmpty else { return nil }
    let root = GitWorktreeRoot.locate(cwd: cwd)
    return make(
      cwd: GitWorktreeRoot.normalizedPath(cwd),
      worktreeRoot: root,
      branch: root.flatMap(GitWorktreeRoot.branch(at:)),
      home: GitWorktreeRoot.normalizedPath(home))
  }

  /// 正規化済みの cwd・worktree ルート・ブランチから表示値を組む（ファイルを読まない）。
  static func make(
    cwd: String, worktreeRoot: String?, branch: String?, home: String
  ) -> HarnessWorkingLocation {
    let folderName: String
    if let worktreeRoot, cwd.hasPrefix(worktreeRoot + "/") {
      let relative = cwd.dropFirst(worktreeRoot.count + 1)
      folderName = leafName(of: worktreeRoot, home: home) + "/" + relative
    } else {
      folderName = leafName(of: cwd, home: home)
    }
    return HarnessWorkingLocation(
      folderName: folderName, fullPath: abbreviated(cwd, home: home), branch: branch)
  }

  private static func leafName(of path: String, home: String) -> String {
    path == home ? "~" : (path as NSString).lastPathComponent
  }

  private static func abbreviated(_ path: String, home: String) -> String {
    if path == home { return "~" }
    guard path.hasPrefix(home + "/") else { return path }
    return "~" + path.dropFirst(home.count)
  }
}
