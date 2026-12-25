import Foundation
import OrbeEditorCore

@MainActor
final class WorkingTreeSide {
  enum Side {
    case document(EditorDocument)
    case missing
    case directory(hasRepository: Bool)
    case unavailable(EditorDiff.Unavailable)
  }

  enum SubmoduleResolution {
    case text(String)
    case decided(EditorDiff.Resolution)
  }

  let id: EditorDiff.Key
  let files: RootFiles
  var onChange: ((EditorDiff.SourceChange) -> Void)?
  private let documents: EditorDiff.Documents
  private let respectsIgnoredRemoval: Bool
  private var wasIgnoredRemoval = false
  private(set) var side: Side
  private(set) var isStale = false
  private var submoduleHead: String??
  private var submoduleHeadRequest = 0
  private var readsSubmoduleHead = false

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
    document?.reconcileWithDisk()
  }

  var document: EditorDocument? {
    if case .document(let document) = side { return document }
    return nil
  }

  func replaceDocument(with next: EditorDocument) -> Bool {
    guard document !== next else { return false }
    side = .document(next)
    return true
  }

  func documentDirtyDidChange() {
    guard isStale, document?.isDirty == false else { return }
    onChange?(.material)
  }

  func refreshIfStale() {
    guard isStale else { return }
    updateWorkingSide()
  }

  func filesDidChange(_ change: RootFiles.Change) {
    guard change.includes(id.root + "/" + id.path) else { return }
    isStale = true
    onChange?(.material)
  }

  func statusDidChange() {
    forgetSubmoduleHead()
    let ignoredNow = isIgnoredRemoval
    if ignoredNow != wasIgnoredRemoval {
      wasIgnoredRemoval = ignoredNow
      isStale = true
    }
  }

  func nestedGitStateDidChange() -> Bool {
    guard case .directory = side else { return false }
    forgetSubmoduleHead()
    return true
  }

  func submoduleSide(fallbackCommit: String?, hasRepository: Bool) -> SubmoduleResolution {
    guard fallbackCommit != nil || hasRepository else { return .decided(.unavailable(.directory)) }
    guard let head = submoduleHead else {
      readSubmoduleHead()
      return .decided(.wait)
    }
    guard let commit = head ?? fallbackCommit else { return .decided(.unavailable(.directory)) }
    return .text(EditorDiff.subproject(commit, dirty: submoduleIsDirty))
  }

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
