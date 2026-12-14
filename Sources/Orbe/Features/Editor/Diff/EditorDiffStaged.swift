import Foundation

/// ステージ済み diff の出どころ——古い側は HEAD の版（rename なら元のパス）、新しい側は index の版。両側とも編集されない版の
/// 本文なので、どちらかの版が替わったときに 1 回、diff が両側と並びを入れ替える（その場か裏かは diff が決める →
/// `EditorDiff.Resolution.revisions`）。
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

  /// HEAD の版を引くパス（ステージ済み側の rename・copy なら元のパス。status から引く）。
  private var headPath: String {
    files.status?.entries[id.path]?.stagedOriginalPath ?? id.path
  }

  /// 根のサービスに本文を追わせる版——HEAD（rename なら元のパス）と index。
  private var interests: Set<RootFiles.Version> {
    [
      RootFiles.Version(path: headPath, revision: .head),
      RootFiles.Version(path: id.path, revision: .index),
    ]
  }

  /// status で関心の版が替わった（rename の元パス）直後など、今の関心の版の状態がまだ無い間は、直前に見せていた両側と並びの
  /// まま待つ。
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

  /// 片側がファイルの本文で、もう片側がサブモジュール（ファイルとサブモジュールの置き換え）。
  private static func replaces(_ old: RootFiles.VersionState, _ new: RootFiles.VersionState)
    -> Bool
  {
    switch (old, new) {
    case (.text, .submodule), (.submodule, .text): true
    default: false
    }
  }

  /// 開いた後の取り直しが済んだ後の status で決まる関心の版の状態から答えた。
  var isCaughtUp: Bool { catchUp?.resolvedAfterSettling == true }
}

/// 根のサービスの知らせ——status（競合の出入り・rename の元パス）と版の本文の変化で、中身を作り直す。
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
