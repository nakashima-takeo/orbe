import Foundation

/// 追加と削除の行数。
struct GitLineCounts: Equatable {
  let added: Int
  let deleted: Int
}

/// 行数を数える、1 つのファイルの差分。
enum GitFileDiff: Equatable {
  /// index ↔ 作業ツリー。
  case workingTree
  /// 未追跡のファイル（空 ↔ 作業ツリー）。
  case untracked
  /// HEAD ↔ index。rename なら HEAD の側は元のパス `originalPath`。
  case staged(originalPath: String?)
}

/// git が数えた行数の読み。数が利用者の設定で変わらないよう、rename の検出・アルゴリズム（myers）・サブモジュールの扱いを
/// 明示し、外部 diff・textconv・色を使わせない。`diff.relative` に依らず worktree の全体を数える。バイナリのファイルは 0 行と
/// 数える。
extension GitRepo {
  /// 観測なので index を書き換えない（書き換えると利用者の git が index.lock で落ちる）。作業ツリーの差分は stat の情報を
  /// index へ書き戻す。これを `diff.autoRefreshIndex` で止める（`--no-optional-locks` では止まらない）。サブモジュールの
  /// 中の status の書き戻しは `--no-optional-locks` で止める。
  private static let diffCommand = [
    "--no-optional-locks", "-c", "diff.autoRefreshIndex=false", "diff",
  ]
  private static let numstatOptions = [
    "--numstat", "-z", "--diff-algorithm=myers", "--no-relative", "--ignore-submodules=none",
    "--no-ext-diff", "--no-textconv", "--no-color",
  ]

  /// index と HEAD の差について、追加の行数と削除の行数を、それぞれ全ファイルで合計する（初回コミット前は空のツリーとの差）。
  /// rename しただけのファイルは 0 行と数える。読めなければ nil。
  func stagedLineCounts(completion: @escaping (GitLineCounts?) -> Void) {
    runner.run(
      Self.diffCommand + ["--cached", "-M"] + Self.numstatOptions, cwd: root,
      transform: { output in
        guard output.isSuccess, let files = Self.parseNumstat(output.stdout) else { return nil }
        return GitLineCounts(
          added: files.reduce(0) { $0 + $1.counts.added },
          deleted: files.reduce(0) { $0 + $1.counts.deleted })
      }, completion: completion)
  }

  /// ファイル `path`（根からの相対パス）の差分 `diff` の行数。差分の無いファイルは 0 行。読めなければ nil。
  func lineCounts(
    of path: String, in diff: GitFileDiff, completion: @escaping (GitLineCounts?) -> Void
  ) {
    let args: [String]
    switch diff {
    case .workingTree:
      args =
        Self.diffCommand + ["--no-renames"] + Self.numstatOptions + ["--", ":(literal)" + path]
    case .untracked:
      // 違いがあれば終了コードは 1。
      args = Self.diffCommand + ["--no-index"] + Self.numstatOptions + ["--", "/dev/null", path]
    case .staged(let originalPath):
      args =
        Self.diffCommand + ["--cached", "-M"] + Self.numstatOptions + ["--"]
        + ([originalPath].compactMap { $0 } + [path]).map { ":(literal)" + $0 }
    }
    runner.run(
      args, cwd: root,
      transform: { output in
        let differs = output.ending == .completed && output.status == 1
        let succeeded = output.isSuccess || (diff == .untracked && differs)
        guard succeeded, let files = Self.parseNumstat(output.stdout) else { return nil }
        return files.first { $0.path == path }?.counts ?? GitLineCounts(added: 0, deleted: 0)
      }, completion: completion)
  }

  /// `--numstat -z` の出力の、ファイルごとの行数と新しい側のパス（UTF-8 として読めなければ nil）。1 件は
  /// `<追加>\t<削除>\t<パス>\0`、rename・copy は `<追加>\t<削除>\t\0<元のパス>\0<パス>\0`。バイナリのファイルは 2 欄とも
  /// `-` で、0 と数える。読めなければ nil。
  private static func parseNumstat(_ data: Data) -> [(path: String?, counts: GitLineCounts)]? {
    func count(_ field: Data) -> Int? {
      guard let text = String(bytes: field, encoding: .utf8) else { return nil }
      return text == "-" ? 0 : Int(text)
    }
    var tokens = data.split(separator: 0, omittingEmptySubsequences: false)[...]
    if tokens.last?.isEmpty == true { tokens = tokens.dropLast() }
    var files: [(path: String?, counts: GitLineCounts)] = []
    while let token = tokens.popFirst() {
      let fields = token.split(separator: 0x09, maxSplits: 2, omittingEmptySubsequences: false)
      guard fields.count == 3, let added = count(fields[0]), let deleted = count(fields[1]) else {
        return nil
      }
      var path = fields[2]
      if path.isEmpty {
        guard tokens.popFirst() != nil, let renamed = tokens.popFirst() else { return nil }
        path = renamed
      }
      files.append(
        (String(bytes: path, encoding: .utf8), GitLineCounts(added: added, deleted: deleted)))
    }
    return files
  }
}
