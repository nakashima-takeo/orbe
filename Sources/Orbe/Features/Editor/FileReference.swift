import Foundation

/// ファイルか、ファイルと行の範囲の参照（`パス`・`パス:83`・`パス:83-86`）。パスの起点は届け先が決める。
struct FileReference: Equatable {
  let url: URL
  /// 1 始まりの行の範囲（ファイルそのものなら nil）。
  var lines: ClosedRange<Int>?

  /// `path` に行を付けた参照。
  func text(path: String) -> String {
    guard let lines else { return path }
    return lines.count == 1
      ? "\(path):\(lines.lowerBound)" : "\(path):\(lines.lowerBound)-\(lines.upperBound)"
  }

  /// 作業フォルダが `cwd` の端末の入力の行へ入れる文字列。`cwd` と同じ worktree の中なら `cwd` からの相対パス、外なら
  /// 絶対パスにし、シェルで 1 つの引数のままになるようエスケープして、続きを打てるよう空白で終える。
  func terminalInput(from cwd: String) -> String {
    let path = SurfaceView.escapeShellPath(
      GitWorktreeRoot.relativePath(of: url.path, from: cwd) ?? url.path)
    return text(path: Self.guardingHead(of: path)) + " "
  }

  /// 先頭が `-`・`+`・`~`・`=` で、オプション・ホーム・zsh のコマンドのパスと解釈されるパスに `./` を付ける。
  private static func guardingHead(of path: String) -> String {
    guard let head = path.unicodeScalars.first, ["-", "+", "~", "="].contains(head) else {
      return path
    }
    return "./" + path
  }
}
