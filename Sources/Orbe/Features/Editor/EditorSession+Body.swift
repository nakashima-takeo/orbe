import Foundation
import OrbeEditorCore

/// 本体——今の画面と、その表示モードから導く中身。
extension EditorSession {
  /// 本体——画面の中身。Files は今の文書（見せ方で、文書の並びか整形表示）、Changes と PR は表示モードが指すスロットの個別か
  /// 保持している一覧（コミットの一覧と個別を含む）。無ければ Changes は空、PR は案内。
  var body: EditorBody {
    switch screen {
    case .files: items.first?.body ?? .empty
    case .changes: diffList(on: .changes).map(EditorBody.diff) ?? .empty
    case .pullRequest: diffList(on: .pullRequest).map(EditorBody.diff) ?? .pullRequestNotice
    }
  }

  /// 本体で編集している文書——本体が文書ならその文書（整形表示を含む）、差分の並びならキーの行き先の区画の新しい側の文書
  /// （無ければ nil）。
  var editedDocument: EditorDocument? {
    switch body {
    case .document(let shown): shown.document
    case .rendered(let shown): shown.document
    case .diff(let list): list.editedDocument
    case .pullRequestNotice, .empty: nil
    }
  }

  /// 本体で編集している文書（`editedDocument`）を保存する。force でなければ、ディスクが変わっていれば失敗する
  /// （→ `EditorDocument.save`）。仮の文書は保存しても仮のまま。文書を使わない本体（ステージ済み diff など）では何もしない。
  func saveEdited(force: Bool = false) throws {
    try editedDocument?.save(force: force)
  }

  /// `link` の文書の無くなった途中のフォルダを、保存で作り直してよいか——根の下で、根が在るときだけ。根は、git 管理下なら
  /// 文書の属する worktree の根、管理外なら連の根。根ごと消えた場所（削除した worktree など）に、ただのフォルダを作らない。
  func mayRecreateFolders(of link: DocumentLink) -> Bool {
    guard let root = link.files.repo == nil ? root : link.files.root else { return false }
    let path = GitWorktreeRoot.normalizedPath(evenIfMissing: link.document.url.path)
    var isDirectory: ObjCBool = false
    return path.hasPrefix(root + "/")
      && FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory)
      && isDirectory.boolValue
  }
}
