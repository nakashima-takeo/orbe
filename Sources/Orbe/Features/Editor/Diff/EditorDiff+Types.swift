import Foundation
import OrbeEditorCore

/// コミット差分の出自（Changes のグラフか、PR のコミットタブか）。
enum CommitOrigin: Hashable {
  case changes
  case pullRequest(PullRequestState)

  var screen: EditorScreen {
    switch self {
    case .changes: .changes
    case .pullRequest: .pullRequest
    }
  }

  var slot: DiffSlot {
    switch self {
    case .changes: .changesCommit
    case .pullRequest: .pullRequestCommit
    }
  }

  var pullRequestState: PullRequestState? {
    if case .pullRequest(let state) = self { return state }
    return nil
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    switch (lhs, rhs) {
    case (.changes, .changes): true
    case (.pullRequest(let a), .pullRequest(let b)): a.key == b.key
    default: false
    }
  }

  func hash(into hasher: inout Hasher) {
    switch self {
    case .changes:
      hasher.combine(0)
    case .pullRequest(let state):
      hasher.combine(1)
      hasher.combine(state.key)
    }
  }
}

extension EditorDiff {
  /// 1 コミットの 1 ファイル差分を特定する値（1 つ目の親 ↔ コミット。初回コミットでは `parent` が nil）。
  struct CommitDiff: Hashable {
    let oid: String
    let parent: String?
    let originalPath: String?
    let origin: CommitOrigin

    var shortSha: String { String(oid.prefix(7)) }
  }

  /// 畳みの状態——利用者が開いた未変更行（古い側の行）と、最後に置いた畳み（古い側の区間の昇順。面は畳みをこの並びの
  /// 添字で指す）。どれも古い側の本文 `old`（その版に無ければ内側の nil）の行で数え、古い側の本文が替われば捨てる——古い側は
  /// 作業ツリーの編集で動かないので、それまでは行をずらさずに持てる。
  struct Folding {
    var old: String??
    var opened = IndexSet()
    var placed: [DiffFolds.Fold] = []
  }

  /// 識別——根・根からの相対パス・種類。
  struct Key: Hashable {
    let root: String
    let path: String
    let kind: Kind

    /// 根とパスは Swift の文字列にそろえて持つ。Foundation から来た文字列（NSString を包んだもの）のままだと、区画の id
    /// として引く・比べるたびに、ハッシュと比較が遅い経路を通る。
    init(root: String, path: String, kind: Kind) {
      var root = root
      var path = path
      root.makeContiguousUTF8()
      path.makeContiguousUTF8()
      self.root = root
      self.path = path
      self.kind = kind
    }

    /// 作業ツリーのファイルの実体のパス。
    var url: URL { URL(fileURLWithPath: root).appendingPathComponent(path) }
  }

  enum Kind: Hashable {
    case workingTree
    case staged
    case allChanges
    /// PR。PR ごとの状態そのものを持ち、識別は状態の key（手元のリポジトリと PR の同一性）——状態を手にしている者
    /// だけが開ける。コミットは識別に入れない——PR に push があっても同じ diff のまま。
    case pullRequest(PullRequestState)
    /// コミットの 1 つ目の親との読むだけの差分。
    case commit(CommitDiff)

    /// この種類の diff を保持するスロット。
    var slot: DiffSlot {
      switch self {
      case .workingTree, .staged, .allChanges: .changes
      case .pullRequest: .pullRequest
      case .commit(let commit): commit.origin.slot
      }
    }

    /// この種類の diff を出す画面。
    var screen: EditorScreen { slot.screen }

    /// 変更タブの操作ガターを使う差分か（PR・コミットは false）。
    var usesStageGutter: Bool {
      switch self {
      case .workingTree, .staged, .allChanges: true
      case .pullRequest, .commit: false
      }
    }

    /// ファイル見出しのスタイル（変更タブは `.changes`、PR・コミットは `.review`）。
    var headerStyle: DiffHeaderStyle {
      switch self {
      case .workingTree, .staged, .allChanges: .changes
      case .pullRequest, .commit: .review
      }
    }

    static func == (lhs: Kind, rhs: Kind) -> Bool {
      switch (lhs, rhs) {
      case (.workingTree, .workingTree), (.staged, .staged), (.allChanges, .allChanges): true
      case (.pullRequest(let a), .pullRequest(let b)): a.key == b.key
      case (.commit(let a), .commit(let b)): a == b
      default: false
      }
    }

    func hash(into hasher: inout Hasher) {
      switch self {
      case .workingTree: hasher.combine(0)
      case .staged: hasher.combine(1)
      case .pullRequest(let state):
        hasher.combine(2)
        hasher.combine(state.key)
      case .allChanges: hasher.combine(3)
      case .commit(let commit):
        hasher.combine(4)
        hasher.combine(commit)
      }
    }
  }

  /// 見せ方。本体の幅で決まる（→ `init(bodyWidth:)`）。
  enum Mode {
    case inline
    case side

    /// 本体の幅 `bodyWidth` での見せ方——境の値（`Theme.Layout.editorDiffSideWidth`）以上なら並列、未満ならインライン。
    init(bodyWidth: CGFloat) {
      self = bodyWidth >= Theme.Layout.editorDiffSideWidth ? .side : .inline
    }
  }

  /// 表示できない理由。
  enum Unavailable: Equatable {
    /// UTF-8 として読めない（バイナリ・別の符号化）。
    case notText
    /// 作業ツリーのパスがシンボリックリンク。
    case symlink
    /// 作業ツリーのパスが、サブモジュールとして見せられないディレクトリ。
    case directory
    /// 作業ツリーのファイルを読めない。
    case unreadable
    /// 競合中。
    case conflicted
    /// git から取れない。
    case failed
    /// 両側とも無い（作業ツリー: 作業ツリーにも index にも無い。ステージ済み: HEAD にも index にも無い。PR: マージベースにも
    /// PR の先頭にも無い）。
    case nowhere
    /// PR のコミットが手元に無く、取りに行っても揃わない。
    case pullRequestCommitsMissing
    /// PR がベースブランチと共通のコミットを持たない。
    case pullRequestUnrelated
  }

  /// 見せられる中身。
  enum Content: Equatable {
    /// 版の本文がまだ届いていない。
    case loading
    case unavailable(Unavailable)
    case ready
  }

  /// 作業ツリー diff が新しい側の文書を引く口と、替わったと知らせる口（文書は実体ごとに 1 つで、セッションが持ち主を数える）。
  struct Documents {
    let open: (URL) throws -> EditorDocument
    /// diff が作業ツリーの姿で新しい側の文書を替えた（引数は前の文書。無かったなら nil）。前の文書は開いている文書の列に
    /// 無ければ閉じる。
    let switched: (EditorDocument?) -> Void
  }

  /// 初めての位置決めの段階。開いた時点に追いついた最初の並びで 1 回だけ、最初の変更区間へ送る（以後の変化では送らない）。
  enum Placement {
    /// 開いた後の根のサービスの取り直しと、その後の状態から作った並びを待っている。
    case catchingUp
    /// 追いついた。面が大きさを持つのを待っている。
    case sizing
    /// 決めた。以後は作り直しで、見えていた所を引き継ぐだけ。
    case placed
  }

  /// 作り直した・借りた新しい側の面で先頭に置く所。
  enum Carried {
    /// 変わらない古い側の行の錨（新しい並びで位置に戻す）。
    case anchor(DiffRows.Anchor)
    /// 前の面の位置（両側とも変わったので錨が無い）。
    case position(RowPosition)
    /// 文書の並びが渡した、Files で読んでいた所。
    case reading(ReadingPosition)
  }

  /// 古い側と新しい側の本文（その版に無い側は nil）。
  struct SideTexts: Equatable, Sendable {
    let old: String?
    let new: String?

    static func == (lhs: SideTexts, rhs: SideTexts) -> Bool {
      utf8Equal(lhs.old, rhs.old) && utf8Equal(lhs.new, rhs.new)
    }
  }

  /// 2 層版の裏計算対象（両側本文とサブモジュール由来フラグ）。
  struct RevisionSpec: Equatable, Sendable {
    let texts: SideTexts
    let isSubmodule: Bool
  }

  /// 今の並びの計画——2 層（作業ツリー・ステージ済み・PR・`HEAD == index` のすべての変更）か 3 層（すべての変更）。
  /// 並びの適用・可視行・位置引き継ぎ・行の移動・最初の変更への移動・追いつき判定のすべてがこの型を網羅 `switch` する。
  enum RowPlan: Equatable {
    case twoWay(LineCorrespondence, newSide: DiffRows.Side)
    case layered(LayeredCorrespondence, newSide: DiffRows.Side)

    var newSide: DiffRows.Side {
      switch self {
      case .twoWay(_, let side), .layered(_, let side): side
      }
    }

    /// 畳み計算・最初の変更への移動に使う、古い側 ↔ 新しい側の変更区間列。
    var changeHunks: [LineHunk] {
      switch self {
      case .twoWay(let lines, _): lines.hunks
      case .layered(let layers, _):
        layers.segments.map { LineHunk(old: $0.head, new: $0.worktree) }
      }
    }
  }

  /// 新しい側の面に載せた並び——見せ方と、並びの計画と、ステージの構成（`ValidLines` や `isSubmodule` の変化を見分ける）。
  struct Applied: Equatable {
    let mode: Mode
    let plan: RowPlan
    let stage: DiffStage.Mode?
  }

  /// 3 層文書 diff の入力組——HEAD・index の本文と、ファイル⇄サブモジュール置換フラグ・サブモジュール由来フラグ。
  struct LayeredDocument: Equatable {
    let head: String?
    let index: String?
    let stagedReplaces: Bool
    let unstagedReplaces: Bool
    let isSubmodule: Bool

    init(
      head: String?, index: String?, stagedReplaces: Bool = false, unstagedReplaces: Bool = false,
      isSubmodule: Bool = false
    ) {
      self.head = head
      self.index = index
      self.stagedReplaces = stagedReplaces
      self.unstagedReplaces = unstagedReplaces
      self.isSubmodule = isSubmodule
    }

    static func == (lhs: LayeredDocument, rhs: LayeredDocument) -> Bool {
      utf8Equal(lhs.head, rhs.head) && utf8Equal(lhs.index, rhs.index)
        && lhs.stagedReplaces == rhs.stagedReplaces
        && lhs.unstagedReplaces == rhs.unstagedReplaces
        && lhs.isSubmodule == rhs.isSubmodule
    }
  }

  /// 3 層版 diff の入力組——HEAD・index・作業ツリーの本文と、ファイル⇄サブモジュール置換フラグ・サブモジュール由来フラグ。
  struct LayeredRevisions: Equatable, Sendable {
    let head: String?
    let index: String?
    let worktree: String?
    let stagedReplaces: Bool
    let unstagedReplaces: Bool
    let isSubmodule: Bool

    init(
      head: String?, index: String?, worktree: String?,
      stagedReplaces: Bool = false, unstagedReplaces: Bool = false,
      isSubmodule: Bool = false
    ) {
      self.head = head
      self.index = index
      self.worktree = worktree
      self.stagedReplaces = stagedReplaces
      self.unstagedReplaces = unstagedReplaces
      self.isSubmodule = isSubmodule
    }

    static func == (lhs: LayeredRevisions, rhs: LayeredRevisions) -> Bool {
      utf8Equal(lhs.head, rhs.head) && utf8Equal(lhs.index, rhs.index)
        && utf8Equal(lhs.worktree, rhs.worktree)
        && lhs.stagedReplaces == rhs.stagedReplaces
        && lhs.unstagedReplaces == rhs.unstagedReplaces
        && lhs.isSubmodule == rhs.isSubmodule
    }
  }

  /// 3 層版の 2 つの行の比べ（`HEAD → index` と `index → 作業ツリー`）と、その行の対応。
  struct RevisionLayers: Sendable {
    let staged: LineComparison
    let unstaged: LineComparison
    let correspondence: LayeredCorrespondence
    /// `staged` の対の新しい側を、作業ツリーの行へ移したもの（→ `LinePairs.carried(through:)`）。
    let stagedInWorktree: LinePairs

    init(staged: LineComparison, unstaged: LineComparison, stagedIndexValidLimit: Int?) {
      self.staged = staged
      self.unstaged = unstaged
      correspondence = LayeredCorrespondence(
        staged: staged, unstaged: unstaged, stagedIndexValidLimit: stagedIndexValidLimit)
      stagedInWorktree = staged.pairs.carried(through: unstaged.hunks)
    }
  }

  /// 解決済みの両側・3 層状態の排他表現（2 層⇄3 層遷移時に旧状態が残らないように 1 箇所で持つ）。
  enum ResolvedState {
    case none
    /// 差分を表示できない。
    case unavailable(Unavailable)
    case document(base: String)
    case documentReplacing(isSubmodule: Bool)
    case revisions(
      texts: SideTexts, comparison: LineComparison, lineDiff: Bool, isSubmodule: Bool)
    case layeredDocument(
      head: String?, index: String?, staged: LineComparison, unstagedReplaces: Bool,
      isSubmodule: Bool)
    case layeredRevisions(LayeredRevisions, layers: RevisionLayers)

    /// 3 層状態で使う中間（`index` 版）の本文。2 層状態・index 不在・未解決では nil。
    var layeredIndex: String? {
      switch self {
      case .layeredDocument(_, let index, _, _, _): index
      case .layeredRevisions(let spec, _): spec.index
      default: nil
      }
    }

    /// 適用済みの解決結果がサブモジュール由来（`Subproject commit` 仮想テキスト）か。
    var isSubmodule: Bool {
      switch self {
      case .none, .unavailable, .document: false
      case .documentReplacing(let isSubmodule): isSubmodule
      case .revisions(_, _, _, let isSubmodule): isSubmodule
      case .layeredDocument(_, _, _, _, let isSubmodule): isSubmodule
      case .layeredRevisions(let spec, _): spec.isSubmodule
      }
    }
  }
}
