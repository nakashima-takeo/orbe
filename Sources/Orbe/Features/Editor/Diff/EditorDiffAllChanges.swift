import Foundation
import OrbeEditorCore

/// 「すべての変更」diff の出どころ——HEAD（rename なら元パス）・index・作業ツリーの 3 版を扱う。
/// `HEAD == index` のファイル（`git add -N` の仮登録を含む）は 2 層経路を返し、
/// `HEAD != index` のファイル（サブモジュール・ファイル⇄サブモジュール置換を含む）は 3 層経路を返す。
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
    workingTree = try WorkingTreeSide(
      id: id, files: files, documents: documents, respectsIgnoredRemoval: true)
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
    guard let entry = files.status?.entries[id.path],
      entry.staged == .renamed || entry.staged == .copied,
      let original = entry.originalPath
    else { return id.path }
    return original
  }

  /// `git add -N`（intent-to-add）で index に空 blob が仮登録されているだけの状態か。
  /// porcelain v2 では作業ツリー側の追加（`1 .A`）・rename（`2 .R`）としてだけ出るため、ステージ済み変更とみなさず index 不在と同等に扱う。
  private var isIntentToAdd: Bool {
    guard let entry = files.status?.entries[id.path] else { return false }
    return entry.unstaged == .added || entry.unstaged == .renamed
  }

  /// `git add -N` の後に作業ツリーから削除された状態（`1 .D`・`HEAD` 不在）か。
  private func isDeletedIntentToAdd(head: ResolvedVersion) -> Bool {
    guard case .absent = head, let entry = files.status?.entries[id.path] else { return false }
    return entry.staged == nil && entry.unstaged == .deleted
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

    var isText: Bool {
      if case .text = self { return true }
      return false
    }

    var isSubmodule: Bool {
      if case .submodule = self { return true }
      return false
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
    let rawIndex: ResolvedVersion
    switch Self.checkVersion(headState) {
    case .ready(let value): head = value
    case .unavailable(let reason): return .unavailable(reason)
    }
    switch Self.checkVersion(indexState) {
    case .ready(let value): rawIndex = value
    case .unavailable(let reason): return .unavailable(reason)
    }
    let index: ResolvedVersion =
      isIntentToAdd || isDeletedIntentToAdd(head: head) ? .absent : rawIndex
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
    guard !isIntentToAdd, let document,
      case .text(let indexText)? = files.state(
        of: RootFiles.Version(path: id.path, revision: .index))
    else { return true }
    return document.hunksAreCurrent && document.hunksBase == indexText
  }

  // MARK: - 作業ツリーの姿ごとの解決

  private func textsEqual(_ head: String, _ index: String) -> Bool {
    // 同一 String ストレージの O(1) 一致で毎回の O(N) 比較を避ける。
    if let cached = cachedEqual, cached.head == head, cached.index == index {
      return cached.equal
    }
    let equal = head == index
    cachedEqual = EqualCheck(head: head, index: index, equal: equal)
    return equal
  }

  private func versionsEqual(_ head: ResolvedVersion, _ index: ResolvedVersion) -> Bool {
    switch (head, index) {
    case (.absent, .absent): true
    case (.text(let a), .text(let b)): textsEqual(a, b)
    case (.submodule(let a), .submodule(let b)): a == b
    default: false
    }
  }

  private static func isTypeSwap(_ a: ResolvedVersion, _ b: ResolvedVersion) -> Bool {
    (a.isText && b.isSubmodule) || (a.isSubmodule && b.isText)
  }

  private func resolveDocument(
    _ document: EditorDocument, head: ResolvedVersion, index: ResolvedVersion
  ) -> EditorDiff.Resolution {
    if versionsEqual(head, index) {
      if case .text(let indexText) = index {
        guard document.hunksBase == indexText else { return .wait }
        return .document(base: indexText)
      }
      return .documentReplacing(old: head.sideText)
    }
    return .layeredDocument(
      EditorDiff.LayeredDocument(
        head: head.sideText, index: index.sideText,
        stagedReplaces: Self.isTypeSwap(head, index), unstagedReplaces: index.isSubmodule))
  }

  private func resolveMissing(
    head: ResolvedVersion, index: ResolvedVersion
  ) -> EditorDiff.Resolution {
    if case (.absent, .absent) = (head, index) { return .unavailable(.nowhere) }
    if case .absent = index {
      // index と作業ツリーが共に不在（D.・.gitignore の git rm --cached 等）なら未ステージ変更は無く 2 層削除と同値。
      return .revisions(EditorDiff.SideTexts(old: head.sideText, new: nil))
    }
    if versionsEqual(head, index) {
      return .revisions(EditorDiff.SideTexts(old: head.sideText, new: nil))
    }
    return .layeredRevisions(
      EditorDiff.LayeredRevisions(
        head: head.sideText, index: index.sideText, worktree: nil,
        stagedReplaces: Self.isTypeSwap(head, index)))
  }

  private func resolveDirectory(
    hasRepository: Bool, head: ResolvedVersion, index: ResolvedVersion
  ) -> EditorDiff.Resolution {
    let fallback: String? = if case .submodule(let commit) = index { commit } else { nil }
    switch workingTree.submoduleSide(fallbackCommit: fallback, hasRepository: hasRepository) {
    case .decided(let decided):
      return decided
    case .text(let newText):
      if versionsEqual(head, index) {
        let texts = EditorDiff.SideTexts(old: head.sideText, new: newText)
        return head.isText ? .revisionsReplacing(texts) : .revisions(texts)
      }
      return .layeredRevisions(
        EditorDiff.LayeredRevisions(
          head: head.sideText, index: index.sideText, worktree: newText,
          stagedReplaces: Self.isTypeSwap(head, index), unstagedReplaces: index.isText))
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
