import Foundation
import OrbeEditorCore

/// 差分の並び——Changes と PR の画面の本体に出す差分の並びを開き、入れ替え、閉じる。Changes は、保持している一覧（識別つき）と
/// 個別の 2 つを持ち、本体に出るのは個別があれば個別、無ければ一覧。PR は個別だけ。
extension EditorSession {
  /// diff `id` を、その種類の画面の個別の差分として開く（作業ツリー・ステージ済みは Changes、PR は PR）。同じ対象の個別の差分が
  /// 開いていればそれを返し、違えば前の個別を手放して入れ替える。保持している一覧は、識別が `list` と同じなら残し、違えば
  /// 手放す（nil は残さない）。作業ツリー diff の新しい側はその実体の文書——開いていればそれを使い、無ければ開いて持つ（列には
  /// 出ない）。どの文書を使うかは diff が作業ツリーの姿から決め直す。テキスト面か面の並びを作れなければ
  /// `EditorSurfaceError.noMetalDevice` で失敗し、前の差分の並びは変わらない。
  @discardableResult
  func openDiff(_ id: EditorDiff.Key, keeping list: DiffListID?) throws -> EditorDiff {
    let screen = id.kind.screen
    if let current = diff(on: screen), current.id == id {
      if releaseHeldList(on: screen, unless: list) { onChange?() }
      return current
    }
    let made = try makeDiffList(.single, lead: nil, files: [id])
    setSingle(made, on: screen)
    releaseHeldList(on: screen, unless: list)
    onChange?()
    guard let diff = made.single else { preconditionFailure("個別の差分の並びは区画の差分を持つ") }
    return diff
  }

  /// 一覧 `id` を、その画面の本体に出し、個別を手放す。同じ識別の一覧を保持していれば、ファイルの列を `files` に替えてそれを
  /// 出す（位置と区画ごとの状態は残る）。違えば前の一覧を手放し、先頭の絵の区画 `lead` を添えて作る。面の並びを作れなければ
  /// `EditorSurfaceError.noMetalDevice` で失敗し、前の差分の並びは変わらない。
  @discardableResult
  func showDiffList(_ id: DiffListID, files: [EditorDiff.Key], lead: SurfaceZone?) throws
    -> EditorDiffList
  {
    let list: EditorDiffList
    if let held = heldDiffList(on: id.screen), held.id == id {
      list = held.list
      list.setFiles(files)
    } else {
      list = try makeDiffList(.files, lead: lead, files: files)
      let previous = changesHeldList?.list
      changesHeldList = (id, list)
      previous?.close()
    }
    setSingle(nil, on: id.screen)
    onChange?()
    return list
  }

  /// 画面 `screen` の、保持している一覧の識別と並び（Changes だけ）。
  func heldDiffList(on screen: EditorScreen) -> (id: DiffListID, list: EditorDiffList)? {
    screen == .changes ? changesHeldList : nil
  }

  /// 画面 `screen` の本体に出る差分の並び——個別があれば個別、無ければ保持している一覧（Files には無いので nil）。
  func diffList(on screen: EditorScreen) -> EditorDiffList? {
    switch screen {
    case .changes: changesSingle ?? changesHeldList?.list
    case .pullRequest: pullRequestDiffList
    case .files: nil
    }
  }

  /// 画面 `screen` の個別の差分（本体に出ているのが個別でなければ nil）。
  func diff(on screen: EditorScreen) -> EditorDiff? { diffList(on: screen)?.single }

  /// 画面 `screen` の差分の並びを、保持している一覧と個別の両方とも閉じる。
  func closeDiff(on screen: EditorScreen) {
    guard diffList(on: screen) != nil else { return }
    setSingle(nil, on: screen)
    releaseHeldList(on: screen, unless: nil)
    onChange?()
  }

  /// 画面 `screen` の個別を `list` に替え、前の個別を手放す（区画が使っていた文書は、持ち主が無くなれば閉じる）。
  func setSingle(_ list: EditorDiffList?, on screen: EditorScreen) {
    let previous: EditorDiffList?
    switch screen {
    case .changes:
      previous = changesSingle
      changesSingle = list
    case .pullRequest:
      previous = pullRequestDiffList
      pullRequestDiffList = list
    case .files: return
    }
    previous?.close()
  }

  /// 画面 `screen` の保持している一覧を、識別が `kept` でなければ手放す。手放したら true。
  @discardableResult
  func releaseHeldList(on screen: EditorScreen, unless kept: DiffListID?) -> Bool {
    guard let held = heldDiffList(on: screen), held.id != kept else { return false }
    changesHeldList = nil
    held.list.close()
    return true
  }

  /// 差分の並びを全部手放す（通知しない）。
  func releaseDiffs() {
    setSingle(nil, on: .changes)
    releaseHeldList(on: .changes, unless: nil)
    setSingle(nil, on: .pullRequest)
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
