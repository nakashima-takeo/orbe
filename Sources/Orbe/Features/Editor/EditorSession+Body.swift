import Foundation
import OrbeEditorCore

extension EditorSession {
  var body: EditorBody {
    switch screen {
    case .files: items.first?.body ?? .empty
    case .changes: diffList(on: .changes).map(EditorBody.diff) ?? .empty
    case .pullRequest: diffList(on: .pullRequest).map(EditorBody.diff) ?? .pullRequestNotice
    }
  }

  var editedDocument: EditorDocument? {
    switch body {
    case .document(let shown): shown.document
    case .rendered(let shown): shown.document
    case .diff(let list): list.editedDocument
    case .pullRequestNotice, .empty: nil
    }
  }

  func saveEdited(force: Bool = false) throws {
    try editedDocument?.save(force: force)
  }

  func mayRecreateFolders(of link: DocumentLink) -> Bool {
    guard let root = link.files.repo == nil ? root : link.files.root else { return false }
    let path = GitWorktreeRoot.normalizedPath(evenIfMissing: link.document.url.path)
    var isDirectory: ObjCBool = false
    return path.hasPrefix(root + "/")
      && FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory)
      && isDirectory.boolValue
  }
}
