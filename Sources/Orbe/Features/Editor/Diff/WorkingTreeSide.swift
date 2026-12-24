import Foundation
import OrbeEditorCore

/// 作業ツリー側の姿（文書・消した・ディレクトリ・表示できない）の読み直し・未保存中の保留・サブモジュール HEAD 読みを担う部品。
/// `EditorDiffWorkingTree` と `EditorDiffAllChanges` が共有する。
@MainActor
final class WorkingTreeSide {
  /// 作業ツリーの姿。
  enum Side {
    /// 開いた文書（開いている文書と共有する）。
    case document(EditorDocument)
    /// 作業ツリーに無い（消した）。
    case missing
    /// ディレクトリ（`hasRepository` は中が取り出したリポジトリ）。
    case directory(hasRepository: Bool)
    case unavailable(EditorDiff.Unavailable)
  }

  /// 作業ツリーのディレクトリをサブモジュールとして解いた結果。
  enum SubmoduleResolution {
    case text(String)
    case decided(EditorDiff.Resolution)
  }

  let id: EditorDiff.Key
  let files: RootFiles
  var onChange: ((EditorDiff.SourceChange) -> Void)?
  private let documents: EditorDiff.Documents
  /// true のとき、status が「ステージ済み削除のみ・作業ツリー不在」（`.gitignore` 対象の `git rm --cached`）なら
  /// ディスク上の無視ファイルを開かず作業ツリー不在として扱う。
  private let respectsIgnoredRemoval: Bool
  private var wasIgnoredRemoval = false
  private(set) var side: Side
  private(set) var isStale = false
  /// 作業ツリーのサブモジュールが取り出しているコミット（外側の nil は未取得、内側の nil は取り出していない）と
  /// 読みの通し番号（読み直しを頼めば前の読みの結果を捨てる）。
  private var submoduleHead: String??
  private var submoduleHeadRequest = 0
  private var readsSubmoduleHead = false

  /// テキスト面を作れなければ `EditorSurfaceError.noMetalDevice` で失敗する。
  init(
    id: EditorDiff.Key, files: RootFiles, documents: EditorDiff.Documents,
    respectsIgnoredRemoval: Bool = false
  ) throws {
    self.id = id
    self.files = files
    self.documents = documents
    self.respectsIgnoredRemoval = respectsIgnoredRemoval
    side = .missing
    wasIgnoredRemoval = isIgnoredRemoval
    side = try readWorkingTree()
    // 監視の知らせより先に開いても（エージェントが書いた直後の open_diff）、書いた中身で始める。
    document?.reconcileWithDisk()
  }

  var document: EditorDocument? {
    if case .document(let document) = side { return document }
    return nil
  }

  /// 新しい側を同じ実体の文書 `next` に差し替える（替えたら true。前の文書は手放さない）。
  func replaceDocument(with next: EditorDocument) -> Bool {
    guard document !== next else { return false }
    side = .document(next)
    return true
  }

  /// 未保存の間に保留した作業ツリーの読み直しを、未保存でなくなった時点で行う。
  func documentDirtyDidChange() {
    guard isStale, document?.isDirty == false else { return }
    onChange?(.material)
  }

  /// 保留していた作業ツリーの読み直しを行う（未保存の間は手放さず保留のまま残す）。
  func refreshIfStale() {
    guard isStale else { return }
    updateWorkingSide()
  }

  /// 作業ツリーのファイルが変わった知らせを受ける。
  func filesDidChange(_ change: RootFiles.Change) {
    guard change.includes(id.root + "/" + id.path) else { return }
    isStale = true
    onChange?(.material)
  }

  /// status が変わった（サブモジュールの状態と `.gitignore` 削除扱いを読み直す）。
  func statusDidChange() {
    forgetSubmoduleHead()
    let ignoredNow = isIgnoredRemoval
    if ignoredNow != wasIgnoredRemoval {
      wasIgnoredRemoval = ignoredNow
      isStale = true
    }
  }

  /// 入れ子の git dir が変わった。ディレクトリならサブモジュールの HEAD 読みをやり直すため true を返す。
  func nestedGitStateDidChange() -> Bool {
    guard case .directory = side else { return false }
    forgetSubmoduleHead()
    return true
  }

  /// 作業ツリーのディレクトリをサブモジュールとして見せる本文——取り出しているコミット（取り出していなければ `fallbackCommit`。
  /// git と同じく変わっていないとみなす）の行。中が変わっていれば `-dirty`。コミットを読み中なら `.wait`。
  func submoduleSide(fallbackCommit: String?, hasRepository: Bool) -> SubmoduleResolution {
    guard fallbackCommit != nil || hasRepository else { return .decided(.unavailable(.directory)) }
    guard let head = submoduleHead else {
      readSubmoduleHead()
      return .decided(.wait)
    }
    guard let commit = head ?? fallbackCommit else { return .decided(.unavailable(.directory)) }
    return .text(EditorDiff.subproject(commit, dirty: submoduleIsDirty))
  }

  // MARK: - 読み直し

  private func updateWorkingSide() {
    if document?.isDirty == true { return }
    isStale = false
    forgetSubmoduleHead()
    let previous = document
    do {
      side = try readWorkingTree()
    } catch {
      side = .unavailable(.unreadable)
    }
    guard document !== previous else { return }
    onChange?(.document(previous: previous))
    documents.switched(previous)
  }

  private var isIgnoredRemoval: Bool {
    guard respectsIgnoredRemoval, let status = files.status else { return false }
    guard let entry = status.entries[id.path] else { return wasIgnoredRemoval }
    return entry.staged == .deleted && entry.unstaged == nil && entry.workingTree == .absent
  }

  /// 作業ツリーの姿——在るか・シンボリックリンクか・ディレクトリか・UTF-8 か・読めるか。
  /// 途中のディレクトリがシンボリックリンクなら、git と同じく無い（リンク先を開かない）。
  private func readWorkingTree() throws -> Side {
    if isIgnoredRemoval { return .missing }
    let url = id.url
    guard !passesSymbolicLink else { return .missing }
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
      return .missing
    }
    switch attributes[.type] as? FileAttributeType {
    case .typeSymbolicLink?: return .unavailable(.symlink)
    case .typeDirectory?:
      return .directory(
        hasRepository: FileManager.default.fileExists(
          atPath: url.appendingPathComponent(".git").path))
    default: break
    }
    do {
      // 開いている文書は読み直さないので、UTF-8 かはファイルから確かめる。
      _ = try EditorDocument.read(url)
      return .document(try documents.open(url.resolvingSymlinksInPath()))
    } catch EditorSurfaceError.noMetalDevice {
      throw EditorSurfaceError.noMetalDevice
    } catch EditorDocumentError.notUTF8 {
      return .unavailable(.notText)
    } catch {
      return .unavailable(.unreadable)
    }
  }

  /// 根から親フォルダまでの途中に、シンボリックリンクがあるか。
  private var passesSymbolicLink: Bool {
    var directory = id.root
    return (id.path as NSString).deletingLastPathComponent.split(separator: "/").contains {
      directory += "/\($0)"
      let attributes = try? FileManager.default.attributesOfItem(atPath: directory)
      return attributes?[.type] as? FileAttributeType == .typeSymbolicLink
    }
  }

  private var submoduleIsDirty: Bool {
    switch files.status?.entries[id.path]?.unstagedSubmodule {
    case .content?, .commit(dirty: true)?: true
    default: false
    }
  }

  private func readSubmoduleHead() {
    guard !readsSubmoduleHead else { return }
    readsSubmoduleHead = true
    let request = submoduleHeadRequest
    files.submoduleHead(of: id.path) { [weak self] head in
      guard let self, request == submoduleHeadRequest else { return }
      readsSubmoduleHead = false
      submoduleHead = .some(head)
      onChange?(.material)
    }
  }

  private func forgetSubmoduleHead() {
    submoduleHead = nil
    submoduleHeadRequest += 1
    readsSubmoduleHead = false
  }
}
