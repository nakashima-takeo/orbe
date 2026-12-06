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
  /// HEAD ↔ 作業ツリー。HEAD の存否・作業ツリーの種類・rename の元パス・index からの削除で 4 象限に分けて測る。
  case headToWorkingTree(
    existsInHead: Bool, workingTree: GitStatus.WorkingTreeKind,
    originalPath: String? = nil, removedFromIndex: Bool = false)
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
    guard let invocation = Self.lineCountInvocation(of: path, in: diff) else {
      DispatchQueue.main.async { completion(GitLineCounts(added: 0, deleted: 0)) }
      return
    }
    runner.run(
      invocation.args, cwd: root,
      transform: { output -> LineCountOutcome in
        let differs = output.ending == .completed && output.status == 1
        let succeeded = output.isSuccess || (invocation.allowsExitCodeOne && differs)
        if !succeeded {
          if let fallback = invocation.gitlinkFallback,
            output.ending == .completed, output.status == 128
          {
            return .gitlinkFallback(
              headPath: fallback.headPath, worktreePath: fallback.worktreePath)
          }
          return .resolved(nil)
        }
        guard let files = Self.parseNumstat(output.stdout) else { return .resolved(nil) }
        return .resolved(Self.selectCounts(from: files, using: invocation.selection))
      },
      completion: { [self] outcome in
        switch outcome {
        case .resolved(let counts): completion(counts)
        case .gitlinkFallback(let headPath, let worktreePath):
          countGitlinkToFile(headPath: headPath, worktreePath: worktreePath, completion: completion)
        }
      })
  }

  private enum LineCountOutcome {
    case resolved(GitLineCounts?)
    case gitlinkFallback(headPath: String, worktreePath: String)
  }

  private enum NumstatSelection {
    case matching(String)
    case first
    case sum
  }

  private struct NumstatFile {
    let path: String?
    let counts: GitLineCounts
    let isBinary: Bool
  }

  /// 1 ファイルの行数計測に使う git 引数と出力の読み方。`AD` のように HEAD にも作業ツリーにも無い場合は nil。
  private struct LineCountInvocation {
    let args: [String]
    /// `--no-index` は差分があると終了コード 1 を返す。
    let allowsExitCodeOne: Bool
    let selection: NumstatSelection
    /// `HEAD:<headPath>` が gitlink（`160000`）で `rc=128` になったときのフォールバック先。
    let gitlinkFallback: (headPath: String, worktreePath: String)?

    init(
      args: [String], allowsExitCodeOne: Bool, selection: NumstatSelection,
      gitlinkFallback: (headPath: String, worktreePath: String)? = nil
    ) {
      self.args = args
      self.allowsExitCodeOne = allowsExitCodeOne
      self.selection = selection
      self.gitlinkFallback = gitlinkFallback
    }
  }

  private static func selectCounts(
    from files: [NumstatFile], using selection: NumstatSelection
  ) -> GitLineCounts {
    switch selection {
    case .matching(let path):
      return files.first { $0.path == path }?.counts ?? GitLineCounts(added: 0, deleted: 0)
    case .first:
      return files.first?.counts ?? GitLineCounts(added: 0, deleted: 0)
    case .sum:
      return GitLineCounts(
        added: files.reduce(0) { $0 + $1.counts.added },
        deleted: files.reduce(0) { $0 + $1.counts.deleted })
    }
  }

  /// `HEAD:<headPath>` が gitlink（`160000`）であることを `ls-tree` で確認したうえで、作業ツリーの通常ファイルとの差を
  /// `git diff HEAD` の型変更（submodule → file）と同じ基準（テキストは `+N −1`、バイナリは `0/0`）で数える。
  private func countGitlinkToFile(
    headPath: String, worktreePath: String, completion: @escaping (GitLineCounts?) -> Void
  ) {
    runner.run(
      ["--no-optional-locks", "ls-tree", "-z", "HEAD", "--", ":(literal)" + headPath], cwd: root,
      transform: { output in
        output.isSuccess && output.stdout.starts(with: "160000 ".utf8)
      },
      completion: { [self] isGitlink in
        guard isGitlink else {
          completion(nil)
          return
        }
        runner.run(
          Self.diffCommand + ["--no-index"] + Self.numstatOptions + [
            "--", "/dev/null", worktreePath,
          ],
          cwd: root,
          transform: { output in
            let differs = output.ending == .completed && output.status == 1
            guard output.isSuccess || differs, let files = Self.parseNumstat(output.stdout) else {
              return nil
            }
            guard let first = files.first else { return GitLineCounts(added: 0, deleted: 1) }
            return first.isBinary
              ? GitLineCounts(added: 0, deleted: 0)
              : GitLineCounts(added: first.counts.added, deleted: 1)
          }, completion: completion)
      })
  }

  private static func lineCountInvocation(of path: String, in diff: GitFileDiff)
    -> LineCountInvocation?
  {
    switch diff {
    case .workingTree:
      return LineCountInvocation(
        args: diffCommand + ["--no-renames"] + numstatOptions + ["--", ":(literal)" + path],
        allowsExitCodeOne: false, selection: .matching(path))
    case .untracked:
      return LineCountInvocation(
        args: diffCommand + ["--no-index"] + numstatOptions + ["--", "/dev/null", path],
        allowsExitCodeOne: true, selection: .first)
    case .staged(let originalPath):
      let paths = ([originalPath].compactMap { $0 } + [path]).map { ":(literal)" + $0 }
      return LineCountInvocation(
        args: diffCommand + ["--cached", "-M"] + numstatOptions + ["--"] + paths,
        allowsExitCodeOne: false, selection: .matching(path))
    case .headToWorkingTree(let inHead, let workingTree, let originalPath, let removedFromIndex):
      return headToWorkingTreeInvocation(
        path: path, existsInHead: inHead, workingTree: workingTree,
        originalPath: originalPath, removedFromIndex: removedFromIndex)
    }
  }

  /// HEAD ↔ 作業ツリーの 4 象限のコマンド組み立て。
  private static func headToWorkingTreeInvocation(
    path: String, existsInHead: Bool, workingTree: GitStatus.WorkingTreeKind,
    originalPath: String?, removedFromIndex: Bool
  ) -> LineCountInvocation? {
    let headPath = originalPath ?? path
    switch (existsInHead, workingTree) {
    case (false, .absent):
      return nil
    case (false, .file):
      return LineCountInvocation(
        args: diffCommand + ["--no-index"] + numstatOptions + ["--", "/dev/null", path],
        allowsExitCodeOne: true, selection: .first)
    case (false, .submodule):
      return LineCountInvocation(
        args: diffCommand + ["--cached", "--no-renames"] + numstatOptions + [
          "--", ":(literal)" + path,
        ],
        allowsExitCodeOne: false, selection: .matching(path))
    case (true, .absent):
      return LineCountInvocation(
        args: diffCommand + ["--no-renames"] + numstatOptions + [
          "HEAD", "--", ":(literal)" + headPath,
        ],
        allowsExitCodeOne: false, selection: .matching(headPath))
    case (true, .file) where originalPath != nil || removedFromIndex:
      // rename 後の重編集（RM）や index から消した後の再作成（DU）は HEAD:<headPath> と作業ツリーを直に比べる。
      return LineCountInvocation(
        args: diffCommand + numstatOptions + ["HEAD:" + headPath, "./" + path],
        allowsExitCodeOne: false, selection: .first,
        gitlinkFallback: (headPath: headPath, worktreePath: path))
    case (true, .submodule) where originalPath != nil:
      let paths = [headPath, path].map { ":(literal)" + $0 }
      return LineCountInvocation(
        args: diffCommand + ["-M"] + numstatOptions + ["HEAD", "--"] + paths,
        allowsExitCodeOne: false, selection: .sum)
    case (true, .file), (true, .submodule):
      return LineCountInvocation(
        args: diffCommand + ["--no-renames"] + numstatOptions + [
          "HEAD", "--", ":(literal)" + path,
        ],
        allowsExitCodeOne: false, selection: .matching(path))
    }
  }

  /// `--numstat -z` の出力の、ファイルごとの行数と新しい側のパス（UTF-8 として読めなければ nil）。1 件は
  /// `<追加>\t<削除>\t<パス>\0`、rename・copy は `<追加>\t<削除>\t\0<元のパス>\0<パス>\0`。バイナリのファイルは 2 欄とも
  /// `-` で、0 と数える。読めなければ nil。
  private static func parseNumstat(_ data: Data) -> [NumstatFile]? {
    func count(_ field: Data) -> (value: Int, isBinary: Bool)? {
      guard let text = String(bytes: field, encoding: .utf8) else { return nil }
      if text == "-" { return (0, true) }
      guard let value = Int(text) else { return nil }
      return (value, false)
    }
    var tokens = data.split(separator: 0, omittingEmptySubsequences: false)[...]
    if tokens.last?.isEmpty == true { tokens = tokens.dropLast() }
    var files: [NumstatFile] = []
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
        NumstatFile(
          path: String(bytes: path, encoding: .utf8),
          counts: GitLineCounts(added: added.value, deleted: deleted.value),
          isBinary: added.isBinary || deleted.isBinary))
    }
    return files
  }
}
