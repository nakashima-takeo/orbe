import Foundation

enum DiffHeaderStageState: Equatable {
  typealias Progress = DiffStageProgress

  case staged
  case partial(Progress?, canStage: Bool)
  case unstaged(canStage: Bool, canDiscard: Bool)

  var isFullyStaged: Bool {
    if case .staged = self { return true }
    return false
  }
}

struct DiffFileHeader: Equatable {
  let folder: String
  let name: String
  let badge: GitStatus.Badge?
  let mark: EditorItemListRow.Mark
  let canOpenFile: Bool
  let viewed: Bool?

  enum Facts: Equatable {
    case changes(ScmChanges.File?, usesDocument: Bool)
    case pullRequest(GitHubPullRequestContent.Change?, isViewed: Bool)
    case commit(GitCommitDetail.File?)
  }

  static func fileName(of path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return path }
    return String(path[path.index(after: slash)...])
  }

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
      badge = file.map { GitStatus.Badge($0.status) }
      self.mark = .none
      canOpenFile = file?.status != .deleted
      viewed = nil
    }
  }
}

extension GitStatus.Badge {
  init(_ change: GitHubPullRequestContent.Change) {
    self = change == .added ? .added : .modified
  }
}

extension DiffFileHeader {
  struct Subject: Equatable {
    let key: EditorDiff.Key
    let usesDocument: Bool
    let mark: EditorItemListRow.Mark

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

    @MainActor func header(scm: ScmPanel, commitDetails: CommitDetailStore? = nil) -> DiffFileHeader
    {
      DiffFileHeader(key, facts: facts(scm: scm, commitDetails: commitDetails), mark: mark)
    }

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
