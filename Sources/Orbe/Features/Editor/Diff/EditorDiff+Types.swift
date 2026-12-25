import Foundation
import OrbeEditorCore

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
  struct CommitDiff: Hashable {
    let oid: String
    let parent: String?
    let originalPath: String?
    let origin: CommitOrigin

    var shortSha: String { String(oid.prefix(7)) }
  }

  struct Folding {
    var old: String??
    var opened = IndexSet()
    var placed: [DiffFolds.Fold] = []
  }

  struct Key: Hashable {
    let root: String
    let path: String
    let kind: Kind

    init(root: String, path: String, kind: Kind) {
      var root = root
      var path = path
      root.makeContiguousUTF8()
      path.makeContiguousUTF8()
      self.root = root
      self.path = path
      self.kind = kind
    }

    var url: URL { URL(fileURLWithPath: root).appendingPathComponent(path) }
  }

  enum Kind: Hashable {
    case workingTree
    case staged
    case allChanges
    case pullRequest(PullRequestState)
    case commit(CommitDiff)

    var slot: DiffSlot {
      switch self {
      case .workingTree, .staged, .allChanges: .changes
      case .pullRequest: .pullRequest
      case .commit(let commit): commit.origin.slot
      }
    }

    var screen: EditorScreen { slot.screen }

    var usesStageGutter: Bool {
      switch self {
      case .workingTree, .staged, .allChanges: true
      case .pullRequest, .commit: false
      }
    }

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

  enum Mode {
    case inline
    case side

    init(bodyWidth: CGFloat) {
      self = bodyWidth >= Theme.Layout.editorDiffSideWidth ? .side : .inline
    }
  }

  enum Unavailable: Equatable {
    case notText
    case symlink
    case directory
    case unreadable
    case conflicted
    case failed
    case nowhere
    case pullRequestCommitsMissing
    case pullRequestUnrelated
  }

  enum Content: Equatable {
    case loading
    case unavailable(Unavailable)
    case ready
  }

  struct Documents {
    let open: (URL) throws -> EditorDocument
    let switched: (EditorDocument?) -> Void
  }

  enum Placement {
    case catchingUp
    case sizing
    case placed
  }

  enum Carried {
    case anchor(DiffRows.Anchor)
    case position(RowPosition)
    case reading(ReadingPosition)
  }

  struct SideTexts: Equatable, Sendable {
    let old: String?
    let new: String?

    static func == (lhs: SideTexts, rhs: SideTexts) -> Bool {
      utf8Equal(lhs.old, rhs.old) && utf8Equal(lhs.new, rhs.new)
    }
  }

  struct RevisionSpec: Equatable, Sendable {
    let texts: SideTexts
    let isSubmodule: Bool
  }

  enum RowPlan: Equatable {
    case twoWay(LineCorrespondence, newSide: DiffRows.Side)
    case layered(LayeredCorrespondence, newSide: DiffRows.Side)

    var newSide: DiffRows.Side {
      switch self {
      case .twoWay(_, let side), .layered(_, let side): side
      }
    }

    var changeHunks: [LineHunk] {
      switch self {
      case .twoWay(let lines, _): lines.hunks
      case .layered(let layers, _):
        layers.segments.map { LineHunk(old: $0.head, new: $0.worktree) }
      }
    }
  }

  struct Applied: Equatable {
    let mode: Mode
    let plan: RowPlan
    let stage: DiffStage.Mode?
  }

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

  struct RevisionLayers: Sendable {
    let staged: LineComparison
    let unstaged: LineComparison
    let correspondence: LayeredCorrespondence
    let stagedInWorktree: LinePairs

    init(staged: LineComparison, unstaged: LineComparison, stagedIndexValidLimit: Int?) {
      self.staged = staged
      self.unstaged = unstaged
      correspondence = LayeredCorrespondence(
        staged: staged, unstaged: unstaged, stagedIndexValidLimit: stagedIndexValidLimit)
      stagedInWorktree = staged.pairs.carried(through: unstaged.hunks)
    }
  }

  enum ResolvedState {
    case none
    case unavailable(Unavailable)
    case document(base: String)
    case documentReplacing(isSubmodule: Bool)
    case revisions(
      texts: SideTexts, comparison: LineComparison, lineDiff: Bool, isSubmodule: Bool)
    case layeredDocument(
      head: String?, index: String?, staged: LineComparison, unstagedReplaces: Bool,
      isSubmodule: Bool)
    case layeredRevisions(LayeredRevisions, layers: RevisionLayers)

    var layeredIndex: String? {
      switch self {
      case .layeredDocument(_, let index, _, _, _): index
      case .layeredRevisions(let spec, _): spec.index
      default: nil
      }
    }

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
