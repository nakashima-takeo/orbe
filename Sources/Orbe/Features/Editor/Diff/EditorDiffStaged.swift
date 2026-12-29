import Foundation

@MainActor
final class EditorDiffStaged: EditorDiffSource {
  let id: EditorDiff.Key
  let files: RootFiles
  var onChange: ((EditorDiff.SourceChange) -> Void)?
  private var catchUp: RootFilesCatchUp?

  init(id: EditorDiff.Key) {
    self.id = id
    files = RootFiles.shared(for: id.root)
    files.addObserver(
      self, versions: interests, counted: [RootFiles.CountedDiff(path: id.path, kind: .staged)])
    catchUp = RootFilesCatchUp(files) { [weak self] in self?.onChange?(.material) }
  }

  deinit {
    let files = self.files
    MainActor.assumeIsolated { files.removeObserver(self) }
  }

  private var headPath: String {
    files.status?.entries[id.path]?.stagedOriginalPath ?? id.path
  }

  private var interests: Set<RootFiles.Version> {
    [
      RootFiles.Version(path: headPath, revision: .head),
      RootFiles.Version(path: id.path, revision: .index),
    ]
  }

  func resolve() -> EditorDiff.Resolution {
    catchUp?.willResolve()
    if files.status?.entries[id.path]?.isConflicted == true { return .unavailable(.conflicted) }
    let head = files.state(of: RootFiles.Version(path: headPath, revision: .head))
    let index = files.state(of: RootFiles.Version(path: id.path, revision: .index))
    guard let head, let index else { return .wait }
    for state in [head, index] {
      if state == .notText { return .unavailable(.notText) }
      if state == .failed { return .unavailable(.failed) }
    }
    let headAbsent = head == .absent || head == .intentToAdd
    let indexAbsent = index == .absent || index == .intentToAdd
    if headAbsent, indexAbsent { return .unavailable(.nowhere) }
    let isSubmodule = Self.isSubmoduleState(head) || Self.isSubmoduleState(index)
    let texts = EditorDiff.SideTexts(
      old: EditorDiff.sideText(head), new: EditorDiff.sideText(index))
    return Self.replaces(head, index)
      ? .revisionsReplacing(texts, isSubmodule: isSubmodule)
      : .revisions(texts, isSubmodule: isSubmodule)
  }

  private static func isSubmoduleState(_ state: RootFiles.VersionState) -> Bool {
    if case .submodule = state { return true }
    return false
  }

  private static func replaces(_ old: RootFiles.VersionState, _ new: RootFiles.VersionState)
    -> Bool
  {
    switch (old, new) {
    case (.text, .submodule), (.submodule, .text): true
    default: false
    }
  }

  var isCaughtUp: Bool { catchUp?.resolvedAfterSettling == true }
}

extension EditorDiffStaged: RootFilesObserver {
  func rootFiles(_ files: RootFiles, filesDidChange change: RootFiles.Change) {}

  func rootFilesStatusDidChange(_ files: RootFiles) {
    files.setVersions(interests, for: self)
    onChange?(.material)
  }

  func rootFiles(_ files: RootFiles, versionDidChange version: RootFiles.Version) {
    onChange?(.material)
  }
}
