import Foundation
import OrbeEditorCore

/// 「すべての変更」diff の出どころ——HEAD（rename なら元パス）・index・作業ツリーの 3 版を扱う。
/// `HEAD == index` のファイルは既存の `.document(base:)` / `.revisions` 経路を返し、
/// `HEAD != index` のファイルは `.layeredDocument` / `.layeredRevisions` を返す。
@MainActor
final class EditorDiffAllChanges: EditorDiffSource {
  let id: EditorDiff.Key
  let files: RootFiles
  var onChange: ((EditorDiff.SourceChange) -> Void)?
  private struct EqualCheck {
    let head: String
    let index: String
    let equal: Bool
  }

  private let workingTree: WorkingTreeSide
  private var catchUp: RootFilesCatchUp?
  private var cachedEqual: EqualCheck?

  /// テキスト面を作れなければ `EditorSurfaceError.noMetalDevice` で失敗する。
  init(id: EditorDiff.Key, documents: EditorDiff.Documents) throws {
    self.id = id
    files = RootFiles.shared(for: id.root)
    workingTree = try WorkingTreeSide(id: id, files: files, documents: documents)
    workingTree.onChange = { [weak self] in self?.onChange?($0) }
    files.addObserver(
      self, versions: interests,
      counted: [RootFiles.CountedDiff(path: id.path, kind: .allChanges)])
    catchUp = RootFilesCatchUp(files) { [weak self] in self?.onChange?(.material) }
  }

  deinit {
    let files = self.files
    MainActor.assumeIsolated { files.removeObserver(self) }
  }

  var document: EditorDocument? { workingTree.document }

  private var headPath: String {
    files.status?.entries[id.path]?.originalPath ?? id.path
  }

  private var interests: Set<RootFiles.Version> {
    [
      RootFiles.Version(path: headPath, revision: .head),
      RootFiles.Version(path: id.path, revision: .index),
    ]
  }

  func replaceDocument(with next: EditorDocument) -> Bool {
    workingTree.replaceDocument(with: next)
  }

  func documentDirtyDidChange() {
    workingTree.documentDirtyDidChange()
  }

  @MainActor
  private enum ResolvedVersion {
    case text(String)
    case submodule(String)
    case absent

    var sideText: String? {
      switch self {
      case .text(let text): text
      case .submodule(let commit): EditorDiff.subproject(commit)
      case .absent: nil
      }
    }
  }

  private enum CheckedVersion {
    case ready(ResolvedVersion)
    case unavailable(EditorDiff.Unavailable)
  }

  private static func checkVersion(_ state: RootFiles.VersionState) -> CheckedVersion {
    switch state {
    case .text(let text): .ready(.text(text))
    case .submodule(let commit): .ready(.submodule(commit))
    case .absent: .ready(.absent)
    case .notText: .unavailable(.notText)
    case .failed: .unavailable(.failed)
    }
  }

  func resolve() -> EditorDiff.Resolution {
    catchUp?.willResolve()
    if files.status?.entries[id.path]?.isConflicted == true { return .unavailable(.conflicted) }
    workingTree.refreshIfStale()
    if case .unavailable(let reason) = workingTree.side { return .unavailable(reason) }
    let headState = files.state(of: RootFiles.Version(path: headPath, revision: .head))
    let indexState = files.state(of: RootFiles.Version(path: id.path, revision: .index))
    guard let headState, let indexState else { return .wait }
    let head: ResolvedVersion
    let index: ResolvedVersion
    switch Self.checkVersion(headState) {
    case .ready(let value): head = value
    case .unavailable(let reason): return .unavailable(reason)
    }
    switch Self.checkVersion(indexState) {
    case .ready(let value): index = value
    case .unavailable(let reason): return .unavailable(reason)
    }
    switch workingTree.side {
    case .document(let document):
      return resolveDocument(document, head: head, index: index)
    case .missing:
      return resolveMissing(head: head, index: index)
    case .directory(let hasRepository):
      return resolveDirectory(hasRepository: hasRepository, head: head, index: index)
    case .unavailable(let reason):
      return .unavailable(reason)
    }
  }

  var isCaughtUp: Bool {
    guard catchUp?.resolvedAfterSettling == true else { return false }
    guard let document,
      case .text(let indexText)? = files.state(
        of: RootFiles.Version(path: id.path, revision: .index))
    else { return true }
    return document.hunksAreCurrent && document.hunksBase == indexText
  }

  // MARK: - 作業ツリーの姿ごとの解決

  private func textsEqual(_ head: String, _ index: String) -> Bool {
    if let cached = cachedEqual, cached.head == head, cached.index == index {
      return cached.equal
    }
    let equal = head == index
    cachedEqual = EqualCheck(head: head, index: index, equal: equal)
    return equal
  }

  private func resolveDocument(
    _ document: EditorDocument, head: ResolvedVersion, index: ResolvedVersion
  ) -> EditorDiff.Resolution {
    switch (head, index) {
    case (.text(let headText), .text(let indexText)):
      if textsEqual(headText, indexText) {
        guard document.hunksBase == indexText else { return .wait }
        return .document(base: indexText)
      }
      return .layeredDocument(head: headText, index: indexText)
    case (.absent, .text(let indexText)):
      return .layeredDocument(head: nil, index: indexText)
    case (.text(let headText), .absent):
      return .layeredDocument(head: headText, index: nil)
    case (.absent, .absent):
      return .documentReplacing(old: nil)
    case (.submodule, _), (_, .submodule):
      return .documentReplacing(old: head.sideText)
    }
  }

  private func resolveMissing(
    head: ResolvedVersion, index: ResolvedVersion
  ) -> EditorDiff.Resolution {
    switch (head, index) {
    case (.text(let headText), .text(let indexText)):
      return textsEqual(headText, indexText)
        ? .revisions(EditorDiff.SideTexts(old: headText, new: nil))
        : .layeredRevisions(head: headText, index: indexText, worktree: nil)
    case (.absent, .text(let indexText)):
      return .layeredRevisions(head: nil, index: indexText, worktree: nil)
    case (.text(let headText), .absent), (.text(let headText), .submodule):
      return .revisions(EditorDiff.SideTexts(old: headText, new: nil))
    case (.submodule, _):
      return .revisions(EditorDiff.SideTexts(old: head.sideText, new: nil))
    case (.absent, .submodule(let commit)):
      return .layeredRevisions(head: nil, index: EditorDiff.subproject(commit), worktree: nil)
    case (.absent, .absent):
      return .unavailable(.nowhere)
    }
  }

  private func resolveDirectory(
    hasRepository: Bool, head: ResolvedVersion, index: ResolvedVersion
  ) -> EditorDiff.Resolution {
    let fallback: String? =
      if case .submodule(let commit) = index {
        commit
      } else if case .submodule(let commit) = head {
        commit
      } else {
        nil
      }
    switch workingTree.submoduleSide(fallbackCommit: fallback, hasRepository: hasRepository) {
    case .decided(let decided):
      return decided
    case .text(let newText):
      let texts = EditorDiff.SideTexts(old: head.sideText, new: newText)
      if case .text = head { return .revisionsReplacing(texts) }
      return .revisions(texts)
    }
  }
}

extension EditorDiffAllChanges: RootFilesObserver {
  func rootFiles(_ files: RootFiles, filesDidChange change: RootFiles.Change) {
    workingTree.filesDidChange(change)
  }

  func rootFilesStatusDidChange(_ files: RootFiles) {
    files.setVersions(interests, for: self)
    workingTree.statusDidChange()
    onChange?(.material)
  }

  func rootFilesNestedGitStateDidChange(_ files: RootFiles) {
    guard workingTree.nestedGitStateDidChange() else { return }
    onChange?(.material)
  }

  func rootFiles(_ files: RootFiles, versionDidChange version: RootFiles.Version) {
    onChange?(.material)
  }
}
