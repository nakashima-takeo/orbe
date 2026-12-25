import Foundation
import OrbeEditorCore

@MainActor
final class EditorDiffWorkingTree: EditorDiffSource {
  let id: EditorDiff.Key
  let files: RootFiles
  var onChange: ((EditorDiff.SourceChange) -> Void)?
  private let workingTree: WorkingTreeSide
  private var catchUp: RootFilesCatchUp?

  init(id: EditorDiff.Key, documents: EditorDiff.Documents) throws {
    self.id = id
    files = RootFiles.shared(for: id.root)
    workingTree = try WorkingTreeSide(id: id, files: files, documents: documents)
    workingTree.onChange = { [weak self] in self?.onChange?($0) }
    files.addObserver(
      self, versions: [RootFiles.Version(path: id.path, revision: .index)],
      counted: [RootFiles.CountedDiff(path: id.path, kind: .workingTree)])
    catchUp = RootFilesCatchUp(files) { [weak self] in self?.onChange?(.material) }
  }

  deinit {
    let files = self.files
    MainActor.assumeIsolated { files.removeObserver(self) }
  }

  var document: EditorDocument? { workingTree.document }
  var workingStale: Bool { workingTree.isStale }

  func replaceDocument(with next: EditorDocument) -> Bool {
    workingTree.replaceDocument(with: next)
  }

  func documentDirtyDidChange() {
    workingTree.documentDirtyDidChange()
  }

  func resolve() -> EditorDiff.Resolution {
    catchUp?.willResolve()
    if files.status?.entries[id.path]?.isConflicted == true { return .unavailable(.conflicted) }
    workingTree.refreshIfStale()
    if case .unavailable(let reason) = workingTree.side { return .unavailable(reason) }
    let index = files.state(of: RootFiles.Version(path: id.path, revision: .index))
    var newText: String?
    var directorySubmodule = false
    if let index, case .directory(let hasRepository) = workingTree.side {
      var indexCommit: String?
      if case .submodule(let commit) = index { indexCommit = commit }
      switch workingTree.submoduleSide(fallbackCommit: indexCommit, hasRepository: hasRepository) {
      case .text(let text):
        newText = text
        directorySubmodule = true
      case .decided(let decided): return decided
      }
    }
    let old: String?
    var indexSubmodule = false
    switch index {
    case nil: return .wait
    case .notText?: return .unavailable(.notText)
    case .failed?: return .unavailable(.failed)
    case .absent?, .intentToAdd?:
      if case .missing = workingTree.side { return .unavailable(.nowhere) }
      old = nil
    case .submodule(let commit)?:
      old = EditorDiff.subproject(commit)
      indexSubmodule = true
    case .text(let text)?:
      guard let document else {
        let texts = EditorDiff.SideTexts(old: text, new: newText)
        return newText == nil
          ? .revisions(texts, isSubmodule: directorySubmodule)
          : .revisionsReplacing(texts, isSubmodule: directorySubmodule)
      }
      guard let base = document.hunksBase(for: .diff) else { return .wait }
      return .document(base: base)
    }
    let isSubmodule = indexSubmodule || directorySubmodule
    if document != nil { return .documentReplacing(old: old, isSubmodule: isSubmodule) }
    return .revisions(EditorDiff.SideTexts(old: old, new: newText), isSubmodule: isSubmodule)
  }

  var isCaughtUp: Bool {
    guard catchUp?.resolvedAfterSettling == true else { return false }
    guard let document,
      case .text(let base)? = files.state(of: RootFiles.Version(path: id.path, revision: .index))
    else { return true }
    return document.hunksAreCurrent && utf8Equal(document.hunksBase(for: .diff), base)
  }
}

extension EditorDiffWorkingTree: RootFilesObserver {
  func rootFiles(_ files: RootFiles, filesDidChange change: RootFiles.Change) {
    workingTree.filesDidChange(change)
  }

  func rootFilesStatusDidChange(_ files: RootFiles) {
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
