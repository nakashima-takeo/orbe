import Foundation

/// `git status --porcelain=v2 -z --branch` の解析結果。ファイルは根からの相対パスで引く。
struct GitStatus: Equatable {
  /// XY の 1 文字。`.`（変更なし）は nil。
  enum Change: Equatable {
    case modified, added, deleted, renamed, copied, typeChanged, unmerged, untracked
  }

  /// 作業ツリー側もサブモジュールのまま変わったときの変わり方。どちらも `git restore` では戻らない（サブモジュールの
  /// HEAD も中のファイルも動かさない）。作業ツリーで消した・ファイルに置き換えたサブモジュールはこれに当たらない。
  enum SubmoduleChange: Equatable {
    /// チェックアウトしているコミットが index と違う。`git add` でステージできる。`dirty` は、中の追跡中のファイルも変わった・
    /// 未追跡のファイルがある。
    case commit(dirty: Bool)
    /// 中のファイルだけが変わった・増えた。`git add` でもステージできない。
    case content
  }

  /// そのパスに在るエントリの種類（porcelain v2 の HEAD・作業ツリーの mode）。
  enum EntryKind: Equatable {
    case absent, file, submodule

    /// `000000` は無い、`160000` はサブモジュール、ほか（シンボリックリンクを含む）はファイル。
    init(mode: Substring) {
      switch mode {
      case "000000": self = .absent
      case "160000": self = .submodule
      default: self = .file
      }
    }
  }

  struct Entry: Equatable {
    let staged: Change?
    let unstaged: Change?
    /// rename・copy の元パス。
    let originalPath: String?
    /// 作業ツリー側の変化がサブモジュールのままの変化なら、その変わり方。
    let unstagedSubmodule: SubmoduleChange?
    /// 作業ツリーに在るそのパスの種類。未追跡の行はファイル。
    let workingTree: EntryKind
    /// HEAD に在るそのパス（rename なら元パス）の種類（porcelain v2 の HEAD mode）。
    let head: EntryKind

    /// HEAD にこのパス（rename なら元パス）が存在するか。
    var existsInHead: Bool { head != .absent }

    init(
      staged: Change?, unstaged: Change?, originalPath: String? = nil,
      unstagedSubmodule: SubmoduleChange? = nil, workingTree: EntryKind = .file,
      head: EntryKind = .file
    ) {
      self.staged = staged
      self.unstaged = unstaged
      self.originalPath = originalPath
      self.unstagedSubmodule = unstagedSubmodule
      self.workingTree = workingTree
      self.head = head
    }

    var isConflicted: Bool { staged == .unmerged || unstaged == .unmerged }

    /// HEAD の版を引くための rename・copy 元パス（ステージ済み側の rename・copy のときだけ返す）。
    var stagedOriginalPath: String? {
      staged == .renamed || staged == .copied ? originalPath : nil
    }

    /// この行の破棄で、行のパスがゴミ箱へ移るか（戻せる）。作業ツリー側の変化が未追跡か、作業ツリーに在る intent-to-add
    /// （`git add -N`。porcelain v2 では作業ツリー側の追加・rename としてだけ出る——通常の追加は index 側）なら移る。rename の
    /// 元パスと、作業ツリーから消えた intent-to-add（作業ツリー側の削除）は index の版へ戻す側。`GitRepo.discard` の選び分け
    /// （呼んだ時点の index に無いもの・`diff-files --diff-filter=A` に出るもの）と同じ規則。
    var discardMovesToTrash: Bool {
      switch unstaged {
      case .untracked?, .added?, .renamed?: true
      default: false
      }
    }
  }

  /// 今のブランチ。HEAD・upstream が動けば値が変わる。
  struct Branch: Equatable {
    /// ブランチ名。nil = detached。
    let name: String?
    /// HEAD のコミット。nil = 初回コミット前。
    let commit: String?
    let upstream: Upstream?
  }

  struct Upstream: Equatable {
    /// git の短い名前（`origin/main`）。
    let name: String
    /// 先行/遅れの数。nil = 不明（upstream の ref が消えた）。
    let divergence: Divergence?
  }

  struct Divergence: Equatable {
    let ahead: Int
    let behind: Int
  }

  /// status の 1 行が指すパス。操作（ステージ・解除・破棄）は元パスも同じ操作に含める——rename の行を解除すると、
  /// 元パスの削除の側も解除される。
  struct Row: Hashable {
    let path: String
    let originalPath: String?

    var paths: [String] { [path] + (originalPath.map { [$0] } ?? []) }
  }

  /// index の 1 パスの版。index に無いパス（ステージした削除・rename の元パス）は `absent`。
  enum IndexVersion: Hashable {
    case absent
    case entry(mode: String, object: String)

    /// git の出力の mode（`000000` は index に無い）と object 名から。
    init(mode: Substring, object: Substring) {
      self = mode == "000000" ? .absent : .entry(mode: String(mode), object: String(object))
    }
  }

  /// ファイル 1 つに付く印。
  enum Badge: Equatable {
    case modified, added, deleted, untracked, conflicted

    /// 変化の印（エクスプローラーとソース管理の行が共有する写し）。
    init(_ change: Change) {
      switch change {
      case .added: self = .added
      case .deleted: self = .deleted
      case .untracked: self = .untracked
      case .unmerged: self = .conflicted
      default: self = .modified
      }
    }
  }

  /// 相対パス → 変化（rename・copy は新しいパスで引く）。未追跡はファイル 1 件ずつ。index から外して作業ツリーに残した
  /// ファイル（`git rm --cached`）は、index 側の削除と作業ツリー側の未追跡を 1 つのエントリに併せ持つ。`.gitignore` に
  /// 当たるファイルは `?` 行が出ないので、index 側の削除だけを持ち、作業ツリーの種類は無い（`absent`）。
  let entries: [String: Entry]
  /// 未追跡のディレクトリ（末尾 `/` 無し）。未追跡の入れ子のリポジトリだけが git にこの形で出る（中は個別に出ない
  /// ので前方一致で引く）。
  let untrackedDirectories: [String]
  /// ブランチのヘッダが無い出力なら nil。
  let branch: Branch?
  /// index と HEAD が違うパス（rename は元パスも）の index の版。XY が同じまま index の中身が変わったことも、値の違いになる。
  let stagedVersions: [String: IndexVersion]
  private let spelling: GitPathSpelling
  /// `entries` の綴りを、大文字と小文字を区別しない鍵で引く表（→ `GitPathSpelling.folded`）。
  private let folded: [String: String]

  init(
    entries: [String: Entry], untrackedDirectories: [String], branch: Branch?,
    stagedVersions: [String: IndexVersion], spelling: GitPathSpelling = .exact
  ) {
    self.entries = entries
    self.untrackedDirectories = untrackedDirectories
    self.branch = branch
    self.stagedVersions = stagedVersions
    self.spelling = spelling
    folded = spelling.folded(entries.keys)
  }

  /// ディスクの綴り `relativePath` のファイルの、`entries` が持つ git の綴り。変化が無ければ nil。
  func gitPath(of relativePath: String) -> String? {
    spelling.gitPath(of: relativePath, in: entries, folded: folded)
  }

  /// ディスクの綴り `relativePath` のファイルの印。エントリがあれば（→ `gitPath(of:)`）、競合なら conflicted、そうでなければ
  /// `unstaged ?? staged` の印（`Badge.init`）。無ければ、未追跡ディレクトリの中なら untracked。
  func badge(of relativePath: String) -> Badge? {
    if let path = gitPath(of: relativePath), let entry = entries[path] {
      if entry.isConflicted { return .conflicted }
      return (entry.unstaged ?? entry.staged).map(Badge.init)
    }
    let inside = untrackedDirectories.contains {
      relativePath == $0 || relativePath.hasPrefix($0 + "/")
    }
    return inside ? .untracked : nil
  }

  /// NUL 区切りの porcelain v2。`1`（通常）・`2`（rename・copy。次のトークンが元パス）・`u`（競合）・
  /// `?`（未追跡）・`# branch.*`（ブランチのヘッダ）を読み、`!`（ignored）・他のヘッダ・不正なトークンは捨てる。
  static func parse(_ data: Data, spelling: GitPathSpelling = .exact) -> GitStatus {
    var entries: [String: Entry] = [:]
    var versions: [String: IndexVersion] = [:]
    var directories: [String] = []
    var headers = BranchHeaders()
    for (token, original) in lines(data) {
      switch token.prefix(2) {
      case "# ":
        headers.read(token)
      case "1 ":
        if let line = ordinary(token) {
          entries[line.path] = merge(entries[line.path], line.entry)
          if line.entry.staged != nil { versions[line.path] = line.index }
        }
      case "2 ":
        if let original, let line = renamed(token, from: original) {
          entries[line.path] = merge(entries[line.path], line.entry)
          if line.entry.staged != nil { versions[line.path] = line.index }
          if line.entry.staged == .renamed { versions[original] = .absent }
        }
      case "u ":
        if let line = unmerged(token) {
          entries[line.path] = Entry(
            staged: .unmerged, unstaged: .unmerged, workingTree: line.workingTree, head: line.head)
        }
      case "? ":
        let path = String(token.dropFirst(2))
        if path.hasSuffix("/") {
          directories.append(String(path.dropLast()))
        } else {
          entries[path] = merge(
            entries[path], Entry(staged: nil, unstaged: .untracked, head: .absent))
        }
      default:
        break
      }
    }
    return GitStatus(
      entries: entries, untrackedDirectories: directories, branch: headers.branch,
      stagedVersions: versions, spelling: spelling)
  }

  /// トークンを行（`2` の行は元パスのトークンと組）に分ける。行の種類は UTF-8 として読む前のバイトで決める——UTF-8 で
  /// 読めない行（非 UTF-8 のパス）は捨てるが、`2` の行はそのときも元パスのトークンを消費する（次の行として読まない）。
  /// 元パスのトークンが無い `2` の行は捨てる。
  private static func lines(_ data: Data) -> [(token: String, original: String?)] {
    var tokens = data.split(separator: 0, omittingEmptySubsequences: false)[...]
    var lines: [(token: String, original: String?)] = []
    while let bytes = tokens.popFirst() {
      guard bytes.prefix(2).elementsEqual("2 ".utf8) else {
        if let token = String(bytes: bytes, encoding: .utf8) { lines.append((token, nil)) }
        continue
      }
      guard let original = tokens.popFirst() else { break }
      if let token = String(bytes: bytes, encoding: .utf8),
        let original = String(bytes: original, encoding: .utf8)
      {
        lines.append((token, original))
      }
    }
    return lines
  }

  /// 同じパスが index 側の変化の行と未追跡の行の両方で出たら（`git rm --cached` の後の `1 D.` と `?`）、行の順に依らず
  /// 1 つに併せる——後の行で上書きすると、ステージ済みの削除が見えず解除もできない。作業ツリーの種類は未追跡の行の側
  /// （index 側の行の作業ツリーの mode は `000000`）。
  private static func merge(_ existing: Entry?, _ entry: Entry) -> Entry {
    guard let existing else { return entry }
    let isUntracked = { (entry: Entry) in entry.staged == nil && entry.unstaged == .untracked }
    let (tracked, untracked) = isUntracked(entry) ? (existing, entry) : (entry, existing)
    guard isUntracked(untracked) else { return entry }
    return Entry(
      staged: tracked.staged, unstaged: tracked.unstaged ?? .untracked,
      originalPath: tracked.originalPath,
      unstagedSubmodule: tracked.unstagedSubmodule,
      workingTree: untracked.workingTree,
      head: tracked.head)
  }

  /// `# branch.oid <commit | (initial)>`・`# branch.head <name | (detached)>`・`# branch.upstream <name>`・
  /// `# branch.ab +A -B`。upstream が在って `branch.ab` が無いのは、upstream の ref が消えたとき。
  private struct BranchHeaders {
    var oid: String?
    var head: String?
    var upstream: String?
    var divergence: Divergence?

    mutating func read(_ token: String) {
      let fields = token.split(separator: " ", maxSplits: 2)
      guard fields.count == 3 else { return }
      let value = String(fields[2])
      switch fields[1] {
      case "branch.oid": oid = value
      case "branch.head": head = value
      case "branch.upstream": upstream = value
      case "branch.ab":
        let counts = value.split(separator: " ")
        guard counts.count == 2, let ahead = Int(counts[0].dropFirst()),
          let behind = Int(counts[1].dropFirst())
        else { return }
        divergence = Divergence(ahead: ahead, behind: behind)
      default: break
      }
    }

    var branch: Branch? {
      guard let oid, let head else { return nil }
      return Branch(
        name: head == "(detached)" ? nil : head, commit: oid == "(initial)" ? nil : oid,
        upstream: upstream.map { Upstream(name: $0, divergence: divergence) })
    }
  }

  /// 変化の行 1 つ（`1`・`2`）。`index` はそのパスの index の版。
  private struct Line {
    let path: String
    let entry: Entry
    let index: IndexVersion
  }

  /// `1 XY sub mH mI mW hH hI path`
  private static func ordinary(_ token: String) -> Line? {
    let fields = token.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false)
    guard fields.count == 9,
      let entry = pair(
        fields[1], sub: fields[2], head: fields[3], worktree: fields[5])
    else {
      return nil
    }
    return Line(
      path: String(fields[8]), entry: entry,
      index: IndexVersion(mode: fields[4], object: fields[7]))
  }

  /// `2 XY sub mH mI mW hH hI Xscore path`（元パスは次のトークン）
  private static func renamed(_ token: String, from original: String) -> Line? {
    let fields = token.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: false)
    guard fields.count == 10,
      let entry = pair(
        fields[1], sub: fields[2], head: fields[3], worktree: fields[5])
    else { return nil }
    return Line(
      path: String(fields[9]),
      entry: Entry(
        staged: entry.staged, unstaged: entry.unstaged, originalPath: original,
        unstagedSubmodule: entry.unstagedSubmodule, workingTree: entry.workingTree,
        head: entry.head),
      index: IndexVersion(mode: fields[4], object: fields[7]))
  }

  /// `u XY sub m1 m2 m3 mW h1 h2 h3 path`
  private struct UnmergedLine {
    let path: String
    let workingTree: EntryKind
    let head: EntryKind
  }

  private static func unmerged(_ token: String) -> UnmergedLine? {
    let fields = token.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
    guard fields.count == 11 else { return nil }
    return UnmergedLine(
      path: String(fields[10]), workingTree: EntryKind(mode: fields[6]),
      head: EntryKind(mode: fields[4]))
  }

  /// `sub` は `N...`（サブモジュールでない）か `S<c><m><u>`（`c` はチェックアウトしているコミットが変わったら `C`、`m` は
  /// 中の追跡中のファイルが変わったら `M`、`u` は中に未追跡のファイルがあれば `U`）。`S` は HEAD・index・作業ツリーのどれか
  /// 1 つでもサブモジュールなら付く。サブモジュールのままの変化は、作業ツリー側が `M` で `C`・`M`・`U` のどれかが立つもの
  /// ——作業ツリーで消した・種類が変わったサブモジュール（`D`・`T`）と、ファイルに置き換えてから編集したもの（`S...`）は
  /// 含めない。
  private static func pair(
    _ xy: Substring, sub: Substring, head headMode: Substring, worktree mode: Substring
  ) -> Entry? {
    let chars = Array(xy)
    guard chars.count == 2 else { return nil }
    let unstaged = change(chars[1])
    let flags = Array(sub)
    let dirty = flags.count == 4 && (flags[2] == "M" || flags[3] == "U")
    let submodule: SubmoduleChange? =
      unstaged == .modified && flags.count == 4 && flags[0] == "S"
      ? (flags[1] == "C" ? .commit(dirty: dirty) : dirty ? .content : nil) : nil
    return Entry(
      staged: change(chars[0]), unstaged: unstaged, unstagedSubmodule: submodule,
      workingTree: EntryKind(mode: mode), head: EntryKind(mode: headMode))
  }

  private static func change(_ c: Character) -> Change? {
    switch c {
    case "M": return .modified
    case "A": return .added
    case "D": return .deleted
    case "R": return .renamed
    case "C": return .copied
    case "T": return .typeChanged
    case "U": return .unmerged
    default: return nil
    }
  }
}
