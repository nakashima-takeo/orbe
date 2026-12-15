import Foundation

/// Changes 見出し右端のステージ状態（PR 画面・競合中・変更なしでは nil）。
enum DiffHeaderStageState: Equatable {
  typealias Progress = DiffStageProgress

  case staged
  case partial(Progress?, canStage: Bool)
  case unstaged(canStage: Bool, canDiscard: Bool)

  /// ファイル全体がステージ済み（見出しを紫面にする）。
  var isFullyStaged: Bool {
    if case .staged = self { return true }
    return false
  }
}

/// 差分のファイルの見出しに出すもの。本体が diff の間、その diff のファイル 1 つについて、左の列の一覧の持ち主（ソース管理
/// パネルの状態・PR ごとの状態）が持つ事実と、新しい側の文書の印から導く（見出しのための状態は持たない）。
struct DiffFileHeader: Equatable {
  /// 根からの相対のフォルダ（末尾の `/` を含む。根の直下なら空）とファイル名。
  let folder: String
  let name: String
  /// 状態の字（一覧にそのファイルが無ければ nil）。
  let badge: GitStatus.Badge?
  /// 新しい側の文書の印（無し・未保存・ディスクが変わった）。
  let mark: EditorItemListRow.Mark
  /// 「ファイルを開く」を押せる。
  let canOpenFile: Bool
  /// 確認済み（確認済みの部品を出さないなら nil）。
  let viewed: Bool?

  /// 一覧の持ち主から読んだ、そのファイルの事実。
  enum Facts: Equatable {
    /// Changes: ソース管理パネルの、その区分・そのパスの行（無ければ nil）と、diff が新しい側に文書を使っているか。
    case changes(ScmChanges.File?, usesDocument: Bool)
    /// PR: PR ごとの状態が持つ変更ファイルのうち、そのパスの変化の種類（変更ファイルに無ければ nil）と、確認済みか。
    case pullRequest(GitHubPullRequestContent.Change?, isViewed: Bool)
    /// コミット: コミット詳細が持つ変更ファイル（詳細未取得・変更ファイルに無ければ nil）。
    case commit(GitCommitDetail.File?)
  }

  /// 相対パスのファイル名部分。
  static func fileName(of path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return path }
    return String(path[path.index(after: slash)...])
  }

  /// diff の識別 `key` のファイルの見出し。`mark` は新しい側の文書の印（作業ツリー diff のときだけ効く）。
  init(_ key: EditorDiff.Key, facts: Facts, mark: EditorItemListRow.Mark) {
    let slash = key.path.lastIndex(of: "/")
    folder = slash.map { String(key.path[...$0]) } ?? ""
    name = slash.map { String(key.path[key.path.index(after: $0)...]) } ?? key.path
    switch facts {
    case .changes(let file, let usesDocument):
      badge = file?.badge
      switch key.kind {
      case .workingTree, .allChanges: self.mark = mark
      case .staged, .pullRequest, .commit: self.mark = .none
      }
      canOpenFile = file?.opensAsFile ?? usesDocument
      viewed = nil
    case .pullRequest(let change, let isViewed):
      badge = change.map(GitStatus.Badge.init)
      self.mark = .none
      canOpenFile = change != .deleted
      viewed = change == nil ? nil : isViewed
    case .commit(let file):
      badge = file.map { GitStatus.Badge(commitStatus: $0.status) }
      self.mark = .none
      canOpenFile = file?.status != .deleted
      viewed = nil
    }
  }
}

extension GitStatus.Badge {
  /// PR の変化の種類から決める状態の字——追加は A、ほかは M（ソース管理と同じ 2 色の印に寄せる）。
  init(_ change: GitHubPullRequestContent.Change) {
    self = change == .added ? .added : .modified
  }

  /// コミット詳細の変更種別から決める状態の字。
  init(commitStatus status: GitStatus.Change) {
    self.init(status)
  }
}

extension DiffFileHeader {
  /// 見出しの値の元になる、diff の値——どの diff か・新しい側に文書を使っているか・その文書の印。上のバーの今の項目と、見出しの
  /// 絵が同じ値を使う。
  struct Subject: Equatable {
    let key: EditorDiff.Key
    /// diff が新しい側に文書を使っている。
    let usesDocument: Bool
    /// 新しい側の文書の印。
    let mark: EditorItemListRow.Mark

    /// diff `diff` の値。
    @MainActor init(_ diff: EditorDiff) {
      key = diff.id
      usesDocument = diff.document != nil
      mark = diff.document.map(EditorItemListRow.Mark.init) ?? .none
    }

    init(key: EditorDiff.Key, usesDocument: Bool, mark: EditorItemListRow.Mark) {
      self.key = key
      self.usesDocument = usesDocument
      self.mark = mark
    }

    /// この diff のファイルの見出しの値。一覧の持ち主（Changes はソース管理パネルの状態 `scm`、PR は diff が持つ PR ごとの
    /// 状態、コミットは共有の詳細キャッシュ `commitDetails`）から読む。
    @MainActor func header(scm: ScmPanel, commitDetails: CommitDetailStore? = nil) -> DiffFileHeader
    {
      DiffFileHeader(key, facts: facts(scm: scm, commitDetails: commitDetails), mark: mark)
    }

    /// この diff のファイルの追加と削除の行数（git と GitHub が数えた値）。Changes は根のサービスがディスクと index について
    /// 数えた値（ソース管理パネルの状態から引く）、PR は PR の中身の変更ファイルの値、コミットは詳細キャッシュの値。まだ数えていなければ nil。
    @MainActor func lineCounts(scm: ScmPanel, commitDetails: CommitDetailStore? = nil)
      -> GitLineCounts?
    {
      switch key.kind {
      case .workingTree, .staged, .allChanges: scm.lineCounts(of: key)
      case .pullRequest(let state): state.changedFiles.lineCounts(of: key.path)
      case .commit(let commit):
        commitDetails?.file(oid: commit.oid, path: key.path).flatMap {
          $0.isBinary ? nil : $0.counts
        }
      }
    }

    @MainActor private func facts(scm: ScmPanel, commitDetails: CommitDetailStore?)
      -> DiffFileHeader.Facts
    {
      switch key.kind {
      case .workingTree, .staged, .allChanges:
        return .changes(scm.file(of: key), usesDocument: usesDocument)
      case .pullRequest(let state):
        return .pullRequest(
          state.changedFiles.change(of: key.path), isViewed: state.isViewed(key.path))
      case .commit(let commit):
        return .commit(commitDetails?.file(oid: commit.oid, path: key.path))
      }
    }
  }
}
