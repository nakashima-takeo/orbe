import Foundation
import OrbeEditorCore

/// diff の差分の並び——Changes と PR の画面の本体に出す差分の並びを開き、入れ替え、閉じる。
extension EditorSession {
  /// diff `id` を、その種類の画面の個別の差分として開く（作業ツリー・ステージ済みは Changes、PR は PR）。同じ対象の個別の差分が
  /// 開いていればそれを返し、違えば前の差分の並びを手放して入れ替える。作業ツリー diff の新しい側はその実体の文書——開いて
  /// いればそれを使い、無ければ開いて持つ（列には出ない）。どの文書を使うかは diff が作業ツリーの姿から決め直す。テキスト面か
  /// 面の並びを作れなければ `EditorSurfaceError.noMetalDevice` で失敗し、前の差分の並びは変わらない。
  @discardableResult
  func openDiff(_ id: EditorDiff.Key) throws -> EditorDiff {
    let screen = id.kind.screen
    if let current = diff(on: screen), current.id == id { return current }
    let list = try makeDiffList(.single, lead: nil, files: [id])
    setDiffList(list, on: screen)
    onChange?()
    guard let diff = list.single else { preconditionFailure("個別の差分の並びは区画の差分を持つ") }
    return diff
  }

  /// ファイル `files`（重ならず、どれも画面 `screen` の種類）の一覧の差分の並びを、先頭の絵の区画 `lead` を添えて開き、前の
  /// 差分の並びを手放して入れ替える。面の並びを作れなければ `EditorSurfaceError.noMetalDevice` で失敗し、前の差分の並びは
  /// 変わらない。
  @discardableResult
  func openDiffList(_ files: [EditorDiff.Key], lead: SurfaceZone?, on screen: EditorScreen) throws
    -> EditorDiffList
  {
    let list = try makeDiffList(.files, lead: lead, files: files)
    setDiffList(list, on: screen)
    onChange?()
    return list
  }

  /// 画面 `screen` の差分の並び（Files には無いので nil）。
  func diffList(on screen: EditorScreen) -> EditorDiffList? {
    switch screen {
    case .changes: changesDiffList
    case .pullRequest: pullRequestDiffList
    case .files: nil
    }
  }

  /// 画面 `screen` の個別の差分（個別の差分の並びでなければ nil）。
  func diff(on screen: EditorScreen) -> EditorDiff? { diffList(on: screen)?.single }

  /// 画面 `screen` の差分の並びを閉じる。
  func closeDiff(on screen: EditorScreen) {
    guard diffList(on: screen) != nil else { return }
    setDiffList(nil, on: screen)
    onChange?()
  }

  /// 画面 `screen` の差分の並びを `list` に替え、前の並びを手放す（区画が使っていた文書は、持ち主が無くなれば閉じる）。
  func setDiffList(_ list: EditorDiffList?, on screen: EditorScreen) {
    let previous = diffList(on: screen)
    switch screen {
    case .changes: changesDiffList = list
    case .pullRequest: pullRequestDiffList = list
    case .files: return
    }
    previous?.close()
  }

  /// 差分の並びを 2 つとも手放す（通知しない）。
  func releaseDiffs() {
    setDiffList(nil, on: .changes)
    setDiffList(nil, on: .pullRequest)
  }

  func makeDiffList(
    _ shape: EditorDiffList.Shape, lead: SurfaceZone?, files: [EditorDiff.Key]
  ) throws -> EditorDiffList {
    let list = try EditorDiffList(
      shape: shape, lead: lead, files: files, surfaces: surfaces,
      documentStack: { [unowned self] in documentStack(of: $0) },
      makeDiff: { [unowned self] id in
        try EditorDiff(id: id, documents: diffSideDocuments, surfaces: surfaces)
      })
    list.onRelease = { [weak self] diff in self?.release(diff.document) }
    return list
  }

  /// diff が新しい側の文書を引く口と、替わったと知らせる口（このセッション）。
  var diffSideDocuments: EditorDiff.Documents {
    EditorDiff.Documents(
      open: { [unowned self] url in try document(for: url) },
      switched: { [weak self] previous in self?.diffDocumentSwitched(from: previous) })
  }

  /// 区画の差分の新しい側の文書が替わった——前の文書は、列に無ければ閉じる。
  func diffDocumentSwitched(from previous: EditorDocument?) {
    release(previous)
    onChange?()
  }
}
