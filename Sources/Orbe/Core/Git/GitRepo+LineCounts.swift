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
  /// HEAD ↔ 作業ツリー。HEAD と作業ツリーの種類・rename の元パス・index からの削除で測り方を決める。
  case headToWorkingTree(
    head: GitStatus.EntryKind, workingTree: GitStatus.EntryKind,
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
    switch Self.lineCountPlan(of: path, in: diff) {
    case .zero:
      DispatchQueue.main.async { completion(GitLineCounts(added: 0, deleted: 0)) }
    case .run(let args, let selection):
      runNumstat(args: args, selection: selection, completion: completion)
    case .addedFile(let path, let deleted):
      countAddedFile(at: path, deleted: deleted, completion: completion)
    case .headBlobToWorktree(let headPath, let worktreePath):
      countHeadBlobToWorktree(
        headPath: headPath, worktreePath: worktreePath, completion: completion)
    }
  }

  private enum LineCountPlan {
    case zero
    case run(args: [String], selection: NumstatSelection)
    case addedFile(path: String, deleted: Int)
    case headBlobToWorktree(headPath: String, worktreePath: String)
  }

  private enum NumstatSelection {
    /// 対象パス集合に一致するレコードの行数を合算する（`headPath` 跡地配下の無関係な別ファイルを除外する）。
    case matching(Set<String>)
    /// 単一比較（blob OID ↔ 作業ツリー）の先頭レコードを取る（空出力は差分なし 0 行）。
    case first
  }

  struct NumstatFile: Equatable {
    let path: String?
    let originalPath: String?
    let counts: GitLineCounts
    let isBinary: Bool
  }

  private func runNumstat(
    args: [String], selection: NumstatSelection, completion: @escaping (GitLineCounts?) -> Void
  ) {
    runner.run(
      args, cwd: root,
      transform: { output in
        guard output.isSuccess, let files = Self.parseNumstat(output.stdout) else { return nil }
        return Self.selectCounts(from: files, using: selection)
      }, completion: completion)
  }

  /// 作業ツリーのファイル（未追跡・新規追加・サブモジュール→ファイル置換）の追加行数を数える。
  /// `git diff --no-index` は FIFO・ディレクトリ向け symlink を辿るため、先に裏スレッドで `lstat` を確認し、
  /// symlink は `readlink` の文字列から行数を算出、通常ファイルのみ `"./" + path` で `--no-index` を呼ぶ。
  private func countAddedFile(
    at path: String, deleted: Int, completion: @escaping (GitLineCounts?) -> Void
  ) {
    let fullPath = (root as NSString).appendingPathComponent(path)
    DispatchQueue.global(qos: .userInitiated).async {
      var info = stat()
      guard lstat(fullPath, &info) == 0 else {
        DispatchQueue.main.async { completion(nil) }
        return
      }
      switch info.st_mode & S_IFMT {
      case S_IFLNK:
        let counts = Self.readlinkLineCount(at: fullPath, sizeHint: Int(info.st_size)).map {
          GitLineCounts(added: $0, deleted: deleted)
        }
        DispatchQueue.main.async { completion(counts) }
      case S_IFREG:
        // ファイル名 `"-"` が標準入力として解釈されないよう `./` を前置する。
        let args =
          Self.diffCommand + ["--no-index"] + Self.numstatOptions + [
            "--", "/dev/null", "./" + path,
          ]
        self.runner.run(
          args, cwd: self.root,
          transform: { output in
            let differs = output.ending == .completed && output.status == 1
            // 0 バイト空ファイルでも 1 レコード返る。空出力の rc=1 は不在・型変化等の失敗。
            guard output.isSuccess || differs, let files = Self.parseNumstat(output.stdout),
              let first = files.first
            else { return nil }
            return first.isBinary
              ? GitLineCounts(added: 0, deleted: 0)
              : GitLineCounts(added: first.counts.added, deleted: deleted)
          }, completion: completion)
      default:
        DispatchQueue.main.async { completion(nil) }
      }
    }
  }

  /// `RM` / `DU` で `HEAD:<headPath>` を直接 `git diff` に渡すと `..` を含むパスでリビジョン範囲インジェクションが起きるため、
  /// 先に `ls-tree` で blob OID を解決し `--end-of-options <oid> -- :(literal)<worktreePath>` で比べる。
  private func countHeadBlobToWorktree(
    headPath: String, worktreePath: String, completion: @escaping (GitLineCounts?) -> Void
  ) {
    treeEntries(at: "HEAD", relativePaths: [headPath]) { [self] entries in
      guard case .file(let oid)? = entries?[headPath] else {
        completion(nil)
        return
      }
      let args =
        Self.diffCommand + Self.numstatOptions + [
          "--end-of-options", oid, "--", ":(literal)" + worktreePath,
        ]
      runNumstat(args: args, selection: .first, completion: completion)
    }
  }

  private static func selectCounts(
    from files: [NumstatFile], using selection: NumstatSelection
  ) -> GitLineCounts {
    switch selection {
    case .matching(let paths):
      return files.reduce(GitLineCounts(added: 0, deleted: 0)) { total, file in
        guard let path = file.path, paths.contains(path) else { return total }
        return GitLineCounts(
          added: total.added + file.counts.added, deleted: total.deleted + file.counts.deleted)
      }
    case .first:
      return files.first?.counts ?? GitLineCounts(added: 0, deleted: 0)
    }
  }

  private static func lineCountPlan(of path: String, in diff: GitFileDiff) -> LineCountPlan {
    switch diff {
    case .workingTree:
      return .run(
        args: diffCommand + ["--no-renames"] + numstatOptions + ["--", ":(literal)" + path],
        selection: .matching([path]))
    case .untracked:
      return .addedFile(path: path, deleted: 0)
    case .staged(let originalPath):
      let paths = ([originalPath].compactMap { $0 } + [path]).map { ":(literal)" + $0 }
      return .run(
        args: diffCommand + ["--cached", "-M"] + numstatOptions + ["--"] + paths,
        selection: .matching([path]))
    case .headToWorkingTree(let head, let workingTree, let originalPath, let removedFromIndex):
      return headToWorkingTreePlan(
        path: path, head: head, workingTree: workingTree,
        originalPath: originalPath, removedFromIndex: removedFromIndex)
    }
  }

  /// HEAD ↔ 作業ツリーのコマンド組み立て。
  private static func headToWorkingTreePlan(
    path: String, head: GitStatus.EntryKind, workingTree: GitStatus.EntryKind,
    originalPath: String?, removedFromIndex: Bool
  ) -> LineCountPlan {
    let headPath = originalPath ?? path
    switch (head, workingTree) {
    case (.absent, .absent):
      return .zero
    case (.absent, .file):
      return .addedFile(path: path, deleted: 0)
    case (.absent, .submodule):
      // 新規追加サブモジュールは作業ツリーに `.git` があり `--no-index` で測れないため `--cached` で gitlink 1 行を取る。
      return .run(
        args: diffCommand + ["--cached", "--no-renames"] + numstatOptions + [
          "--", ":(literal)" + path,
        ],
        selection: .matching([path]))
    case (.file, .absent), (.submodule, .absent):
      return .run(
        args: diffCommand + ["--no-renames"] + numstatOptions + [
          "HEAD", "--", ":(literal)" + headPath,
        ],
        selection: .matching([headPath]))
    case (.submodule, .file):
      // サブモジュール→ファイル置換（`DU`・`T`）は git の型変更と同じ基準（テキスト `+N −1`、バイナリ `0/0`）で数える。
      return .addedFile(path: path, deleted: 1)
    case (.file, .file) where originalPath != nil || removedFromIndex:
      return .headBlobToWorktree(headPath: headPath, worktreePath: path)
    case (.submodule, .submodule) where originalPath != nil,
      (.file, .submodule) where originalPath != nil:
      // サブモジュール rename はコミット移動で削除＋追加 2 レコードへ割れうるため `-M` と対象 2 パス一致合算を使う。
      let paths = [headPath, path].map { ":(literal)" + $0 }
      return .run(
        args: diffCommand + ["-M"] + numstatOptions + ["HEAD", "--"] + paths,
        selection: .matching([headPath, path]))
    case (.file, .file), (.submodule, .submodule), (.file, .submodule):
      return .run(
        args: diffCommand + ["--no-renames"] + numstatOptions + [
          "HEAD", "--", ":(literal)" + path,
        ],
        selection: .matching([path]))
    }
  }

  private static func readlinkLineCount(at path: String, sizeHint: Int) -> Int? {
    var capacity = max(sizeHint + 1, Int(PATH_MAX))
    for _ in 0..<4 {
      var buffer = [CChar](repeating: 0, count: capacity)
      let length = buffer.withUnsafeMutableBufferPointer { pointer -> Int in
        guard let base = pointer.baseAddress else { return -1 }
        return readlink(path, base, pointer.count)
      }
      guard length >= 0 else { return nil }
      if length < capacity {
        return lineCount(of: buffer.prefix(length))
      }
      capacity *= 2
    }
    return nil
  }

  private static func lineCount(of bytes: ArraySlice<CChar>) -> Int {
    guard !bytes.isEmpty else { return 0 }
    let newline = CChar(0x0A)
    var lines = 0
    for byte in bytes where byte == newline { lines += 1 }
    if bytes.last != newline { lines += 1 }
    return lines
  }

  /// `--numstat -z` の出力の、ファイルごとの行数と新しい側・元の側のパス（UTF-8 として読めなければ nil）。1 件は
  /// `<追加>\t<削除>\t<パス>\0`、rename・copy は `<追加>\t<削除>\t\0<元のパス>\0<パス>\0`。バイナリのファイルは 2 欄とも
  /// `-` で、0 と数える。読めなければ nil。
  static func parseNumstat(_ data: Data) -> [NumstatFile]? {
    var tokens = data.split(separator: 0, omittingEmptySubsequences: false)[...]
    if tokens.last?.isEmpty == true { tokens = tokens.dropLast() }
    return parseNumstat(tokens)
  }

  /// NUL 分割済みの `--numstat -z` トークン列を解析する（末尾の空要素は呼び手側で除いて渡す）。
  static func parseNumstat(_ tokens: ArraySlice<Data>) -> [NumstatFile]? {
    func count(_ field: Data) -> (value: Int, isBinary: Bool)? {
      guard let text = String(bytes: field, encoding: .utf8) else { return nil }
      if text == "-" { return (0, true) }
      guard let value = Int(text) else { return nil }
      return (value, false)
    }
    var remaining = tokens
    var files: [NumstatFile] = []
    while let token = remaining.popFirst() {
      let fields = token.split(separator: 0x09, maxSplits: 2, omittingEmptySubsequences: false)
      guard fields.count == 3, let added = count(fields[0]), let deleted = count(fields[1]) else {
        return nil
      }
      var path = fields[2]
      var originalPath: String?
      if path.isEmpty {
        guard let original = remaining.popFirst(), let renamed = remaining.popFirst() else {
          return nil
        }
        originalPath = String(bytes: original, encoding: .utf8)
        path = renamed
      }
      files.append(
        NumstatFile(
          path: String(bytes: path, encoding: .utf8),
          originalPath: originalPath,
          counts: GitLineCounts(added: added.value, deleted: deleted.value),
          isBinary: added.isBinary || deleted.isBinary))
    }
    return files
  }
}
