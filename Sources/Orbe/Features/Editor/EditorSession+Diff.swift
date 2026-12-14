import Foundation
import OrbeEditorCore

/// 差分の並び——Changes と PR の画面の本体に出す差分の並びを開き、入れ替え、閉じる。どちらの画面も、保持している一覧
/// （識別つき）と個別の 2 つを持ち、本体に出るのは個別があれば個別、無ければ一覧。
extension EditorSession {
  /// Changes の個別の差分の戻り先の決め方。
  enum DiffReturn: Equatable {
    /// 一覧の見出しパスから入った個別——常に入った一覧へ戻る（その一覧を保持する）。
    case fixed(DiffListID)
    /// 一覧以外（左の列・⌘P・`open_diff`）から開いた個別——押した時点の戻り先へ戻り、一致するときだけ保持している一覧を
    /// 再利用する。
    case dynamic(keeping: DiffListID?)

    var pinnedList: DiffListID? {
      if case .fixed(let id) = self { return id }
      return nil
    }

    var keptList: DiffListID? {
      switch self {
      case .fixed(let id): id
      case .dynamic(let keeping): keeping
      }
    }
  }

  /// diff `id` を、その種類の画面の個別の差分として開く（作業ツリー・ステージ済みは Changes、PR は PR）。同じ対象の個別の差分が
  /// 開いていればそれを返し、違えば前の個別を手放して入れ替える。保持している一覧は、`returnTo` の残す識別と同じなら残し、
  /// 違えば手放す（nil は残さない）。固定の戻り先は `.fixed` のときだけ覚え、`.dynamic` では外す。作業ツリー diff の新しい側は
  /// その実体の文書——開いていればそれを使い、無ければ開いて持つ（列には出ない）。どの文書を使うかは diff が作業ツリーの姿から
  /// 決め直す。テキスト面か面の並びを作れなければ `EditorSurfaceError.noMetalDevice` で失敗し、前の差分の並びは変わらない。
  @discardableResult
  func openDiff(_ id: EditorDiff.Key, returnTo target: DiffReturn = .dynamic(keeping: nil)) throws
    -> EditorDiff
  {
    let screen = id.kind.screen
    let pinned = screen == .changes ? target.pinnedList : nil
    let kept = target.keptList
    if let current = diff(on: screen), current.id == id {
      let pinChanged = screen == .changes && changesPinnedReturnList != pinned
      if screen == .changes { changesPinnedReturnList = pinned }
      if releaseHeldList(on: screen, unless: kept) || pinChanged { onChange?() }
      return current
    }
    let made = try makeDiffList(.single, lead: nil, files: [id], screen: screen)
    setSingle(made, on: screen, pinnedReturnList: pinned)
    releaseHeldList(on: screen, unless: kept)
    onChange?()
    guard let diff = made.single else { preconditionFailure("個別の差分の並びは区画の差分を持つ") }
    return diff
  }

  /// 一覧 `id` を、その画面の本体に出し、個別を手放す。同じ識別の一覧を保持していれば、ファイルの列を `files` に替えてそれを
  /// 出す（位置と区画ごとの状態は残る）。違えば前の一覧を手放し、先頭の絵の区画 `lead` を添えて作る。面の並びを作れなければ
  /// `EditorSurfaceError.noMetalDevice` で失敗し、前の差分の並びは変わらない。
  @discardableResult
  func showDiffList(_ id: DiffListID, files: [EditorDiff.Key], lead: (any EditorDiffLead)?) throws
    -> EditorDiffList
  {
    let list: EditorDiffList
    if let held = heldDiffList(on: id.screen), held.id == id {
      list = held.list
      list.setFiles(files)
    } else {
      list = try makeDiffList(.files, lead: lead, files: files, screen: id.screen)
      let previous = heldDiffList(on: id.screen)?.list
      setHeldList((id, list), on: id.screen)
      previous?.close()
    }
    setSingle(nil, on: id.screen)
    onChange?()
    return list
  }

  /// 画面 `screen` の、保持している一覧の識別と並び（Changes と PR）。
  func heldDiffList(on screen: EditorScreen) -> (id: DiffListID, list: EditorDiffList)? {
    switch screen {
    case .changes: changesHeldList
    case .pullRequest: pullRequestHeldList
    case .files: nil
    }
  }

  /// 画面 `screen` の、一覧の見出しパスから入った個別の固定の戻り先（一覧以外から開いた個別や個別が無い間は nil）。
  func pinnedReturnList(on screen: EditorScreen) -> DiffListID? {
    screen == .changes ? changesPinnedReturnList : nil
  }

  /// 画面 `screen` の本体に出る差分の並び——個別があれば個別、無ければ保持している一覧（Files には無いので nil）。
  func diffList(on screen: EditorScreen) -> EditorDiffList? {
    switch screen {
    case .changes: changesSingle ?? changesHeldList?.list
    case .pullRequest: pullRequestSingle ?? pullRequestHeldList?.list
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
  func setSingle(
    _ list: EditorDiffList?, on screen: EditorScreen, pinnedReturnList: DiffListID? = nil
  ) {
    let previous: EditorDiffList?
    switch screen {
    case .changes:
      previous = changesSingle
      changesSingle = list
      changesPinnedReturnList = list == nil ? nil : pinnedReturnList
    case .pullRequest:
      previous = pullRequestSingle
      pullRequestSingle = list
    case .files: return
    }
    previous?.close()
  }

  /// 画面 `screen` の保持している一覧を、識別が `kept` でなければ手放す。手放したら true。
  @discardableResult
  func releaseHeldList(on screen: EditorScreen, unless kept: DiffListID?) -> Bool {
    guard let held = heldDiffList(on: screen), held.id != kept else { return false }
    setHeldList(nil, on: screen)
    held.list.close()
    return true
  }

  /// 差分の並びを全部手放す（通知しない）。
  func releaseDiffs() {
    setSingle(nil, on: .changes)
    releaseHeldList(on: .changes, unless: nil)
    setSingle(nil, on: .pullRequest)
    releaseHeldList(on: .pullRequest, unless: nil)
  }

  private func setHeldList(
    _ entry: (id: DiffListID, list: EditorDiffList)?, on screen: EditorScreen
  ) {
    switch screen {
    case .changes: changesHeldList = entry
    case .pullRequest: pullRequestHeldList = entry
    case .files: break
    }
  }

  func makeDiffList(
    _ shape: EditorDiffList.Shape, lead: (any EditorDiffLead)?, files: [EditorDiff.Key],
    screen: EditorScreen
  ) throws -> EditorDiffList {
    let list = try EditorDiffList(
      shape: shape, lead: lead, files: files, usesActionGutter: screen == .changes,
      surfaces: surfaces,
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
