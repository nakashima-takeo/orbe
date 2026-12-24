import Foundation
import OrbeEditorCore

/// 作業ツリー diff の出どころ——古い側は index の版、新しい側は作業ツリーの姿（文書・消した・ディレクトリ・表示できない）。
/// 新しい側の文書は開いている文書と共有する文書（実体ごとに 1 つで、`documents` が引く）で、diff の中でも編集できる。
/// サブモジュールは「Subproject commit」の行で見せる。
///
/// 差分は文書のハンク（裏・版つき・編集でずらす）そのもので、古い側はそのハンクが比べた底から作る——底とハンクと今の
/// 本文の組は文書の中で食い違わないので、差し込みが古い側の本文とも今の本文ともずれない。
@MainActor
final class EditorDiffWorkingTree: EditorDiffSource {
  let id: EditorDiff.Key
  let files: RootFiles
  var onChange: ((EditorDiff.SourceChange) -> Void)?
  private let workingTree: WorkingTreeSide
  private var catchUp: RootFilesCatchUp?

  /// テキスト面を作れなければ `EditorSurfaceError.noMetalDevice` で失敗する。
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
        // 作業ツリーのディレクトリをサブモジュールの行で見せるなら、ファイルとサブモジュールの置き換え。
        return newText == nil
          ? .revisions(texts, isSubmodule: directorySubmodule)
          : .revisionsReplacing(texts, isSubmodule: directorySubmodule)
      }
      // 文書の行差分が新しい底に対する結果になるまでは、前の底とその行差分の組のまま。
      guard let base = document.hunksBase(for: .diff) else { return .wait }
      return .document(base: base)
    }
    let isSubmodule = indexSubmodule || directorySubmodule
    // 古い側が文書の底ではない（index の版に無い・サブモジュールの行）。このとき文書は底を持たず、行差分もその知らせも無い。
    if document != nil { return .documentReplacing(old: old, isSubmodule: isSubmodule) }
    return .revisions(EditorDiff.SideTexts(old: old, new: newText), isSubmodule: isSubmodule)
  }

  /// 開いた後の取り直しが済んだ後の状態から答えた。さらに文書があれば、その行差分が今の index の本文に対して今の本文で
  /// 取った結果である。
  var isCaughtUp: Bool {
    guard catchUp?.resolvedAfterSettling == true else { return false }
    guard let document,
      case .text(let base)? = files.state(of: RootFiles.Version(path: id.path, revision: .index))
    else { return true }
    return document.hunksAreCurrent && utf8Equal(document.hunksBase(for: .diff), base)
  }
}

/// 根のサービスの知らせ——作業ツリーのファイル・status・入れ子の git dir・index の版の本文の変化で、中身を作り直す。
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
