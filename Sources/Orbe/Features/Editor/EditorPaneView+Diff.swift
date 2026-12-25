import AppKit
import OrbeEditorCore

/// 差分の本体——差分の並び（`EditorDiffList`）の面の並びを本体の矩形いっぱいに置く。区画の見出し・中身・境の線は並びが描き、
/// pane は見せ方（本体の幅で決まる）と左右の面の幅を置き、見出しの押下と境のドラッグを受ける。見え方の付け外しは並びの
/// `present` / `dismiss`。
extension EditorPaneView {
  /// 本体が差分の並びなら、その並び。
  var diffList: EditorDiffList? {
    if case .diff(let list) = body { return list }
    return nil
  }

  /// 本体が個別の差分なら、その差分。
  var diff: EditorDiff? { diffList?.single }

  /// 本体の今の幅での見せ方。
  var fittingDiffMode: EditorDiff.Mode { EditorDiff.Mode(bodyWidth: bodyRect.width) }

  /// 本体の今の幅での、並列の左右の面の幅（並びの境幅を差し引く）。
  func diffWidths(for list: EditorDiffList) -> DiffSideSplit.Widths {
    diffSplit.widths(in: bodyRect.width, dividerWidth: list.layout.divider.width)
  }

  /// 差分の並びを本体に載せる——通知を結び、面の並びの view を本体に置き、本体の幅で決まる見せ方で見せる。
  func showDiff(_ list: EditorDiffList) {
    list.surfaceHost = self
    list.onChange = { [weak self, weak list] in
      guard let self, let list, diffList === list else { return }
      diffListDidChange()
    }
    list.onFocusChange = { [weak self] in self?.focusDidChange() }
    list.onConfirm = { [weak self, weak list] content, action in
      guard let self, let list, diffList === list else { return }
      confirm.show(content, confirm: action)
    }
    list.onHeaderPress = { [weak self] key, control in self?.headerDidPress(key, control) }
    list.onHeaderMenu = { [weak self, weak list] key in
      guard let self, let list else { return nil }
      return diffHeaderMenu(key, in: list)
    }
    list.onCommentMenu = { [weak self] target in self?.commentMenu(target) }
    list.onStageAction = { [weak self, weak list] key, action in
      guard let self, let list, diffList === list else { return }
      stageActionDidOccur(key, action, in: list)
    }
    list.onLineSelectionChange = { [weak self, weak list] change in
      guard let self, let list, diffList === list else { return }
      diffLineSelectionDidChange(in: list, change: change)
    }
    list.onDividerDrag = { [weak self] left in self?.moveDiffDivider(toLeft: left) }
    list.onDividerReset = { [weak self] in self?.evenDiffSides() }
    list.headerFacts = { [weak self] key, diff, shape in self?.headerFacts(key, diff, shape) }
    syncHeldDiffListBeforePresent(list)
    syncSelectionBanner(for: list)
    installBody(list.stack.view)
    list.present(fittingDiffMode, widths: diffWidths(for: list))
    list.refreshHeaders()
  }

  /// `showDiff(_:)` の `present` 直前で、裏にいる間に更新された保持済み一覧を最新のファイル列と先頭絵へ同期する。
  func syncHeldDiffListBeforePresent(_ list: EditorDiffList) {
    guard let session = group?.editor,
      let held = DiffSlot.allCases.compactMap({ session.heldDiffList(in: $0) }).first(where: {
        $0.list === list
      })
    else { return }
    switch held.id {
    case .allChanges, .section:
      if changesListPendingSync === list {
        changesListPendingSync = nil
        let files = ScmBodyRules.files(of: held.id, root: scm.root, in: scm.changes)
        if list.files != files { list.setFiles(files) }
      }
      list.redrawLead()
    case .commit(let oid, let origin):
      if commitDetails.detail(oid: oid) != nil {
        let files = commitFileKeys(oid: oid, origin: origin)
        if list.files != files { list.setFiles(files) }
      }
      list.redrawLead()
    case .pullRequestOverview(let state):
      syncPullRequestOverviewList(list, of: state)
    }
  }

  /// 見せている差分の並びの見せ方を本体の幅に合わせる（配置の最初に呼ぶ）。面が見えていない間は見せ直さず、見えたときの
  /// 配置で合わせる。
  func fitDiffMode() {
    let mode = fittingDiffMode
    guard let diffList, isFaceVisible, let presented = diffList.presented, presented != mode else {
      return
    }
    diffList.present(mode, widths: diffWidths(for: diffList))
  }

  /// 差分の並びを本体から外す——通知を解き、行とスレッドを見せる要求を取り消し、面の並びの view を外し、見せるのをやめる（文書の面の見え方は、
  /// 次に見せる側が載せる）。
  func hideDiff(_ list: EditorDiffList) {
    list.onChange = nil
    list.onFocusChange = nil
    list.onConfirm = nil
    list.onHeaderPress = nil
    list.onHeaderMenu = nil
    list.onCommentMenu = nil
    list.onStageAction = nil
    list.onLineSelectionChange = nil
    list.onDividerDrag = nil
    list.onDividerReset = nil
    list.headerFacts = nil
    list.endReveal()
    list.stack.view.removeFromSuperview()
    list.dismiss()
  }

  /// 差分の並びの区画の中身・面・キーの行き先が変わった——本体で編集する文書を結び直し、配置を頼む。
  private func diffListDidChange() {
    bindEditedDocument()
    diffList?.refreshHeaders()
    refreshCurrentItem()
    needsLayout = true
  }

  /// 面の並びを本体の矩形（バナー表示時は上端を押し下げた矩形）に置き、必要ならスクロール補正を同一取引内で適用する。
  func layoutDiff(_ list: EditorDiffList, selectionScroll: SelectionScrollTransition? = nil) {
    let banner = selectionBannerHeight
    selectionBannerHost.isHidden = banner <= 0
    selectionBannerHost.frame = NSRect(
      x: bodyRect.minX, y: bodyRect.minY, width: bodyRect.width, height: banner)
    let previousScrollY = list.stack.verticalPosition
    list.stack.view.frame = diffStackRect
    applySelectionScroll(selectionScroll, for: list, previousScrollY: previousScrollY)
    list.setWidths(diffWidths(for: list))
  }

  /// ドラッグ中の左の面の幅。境が動いたときだけ分け方を書き換え、その場で置き直す（次の描画を待たない）。
  func moveDiffDivider(toLeft left: CGFloat) {
    let dividerWidth = diffList?.layout.divider.width ?? Theme.Stroke.hairline
    guard diffSplit.moveDivider(toLeft: left, in: bodyRect.width, dividerWidth: dividerWidth) else {
      return
    }
    needsLayout = true
    layoutSubtreeIfNeeded()
  }

  /// 左右の面を等分に戻し、その場で置き直す。
  func evenDiffSides() {
    guard diffSplit != .even else { return }
    diffSplit = .even
    needsLayout = true
    layoutSubtreeIfNeeded()
  }

  /// 直下のタブ種別変化を上のバーと空状態の root へ反映する。
  func syncUnderlayKind(from previous: EditorUnderlayKind) {
    guard underlayKind != previous else { return }
    shell.underlayKind = underlayKind
    refreshFace()
  }

  /// 本体が空のときの器と、PR の案内の host の見え隠れと中身。
  func refreshFace() {
    let isEmpty = if case .empty = body { true } else { false }
    if faceHost.isHidden == isEmpty { faceHost.isHidden = !isEmpty }
    let showsNotice = if case .pullRequestNotice = body { true } else { false }
    if pullRequestNoticeHost.isHidden == showsNotice {
      pullRequestNoticeHost.isHidden = !showsNotice
    }
    let screen = emptyScreen
    if faceHost.rootView.screen != screen || faceHost.rootView.underlayKind != underlayKind {
      faceHost.rootView = faceRoot()
    }
  }

  /// 空の器の root。空・使えないときの表示は今のソース管理パネルの状態と直下のタブ種別を読む。
  func faceRoot() -> EditorFaceRoot {
    EditorFaceRoot(
      localization: localization, screen: emptyScreen, scm: scm, underlayKind: underlayKind)
  }

  /// 空の器に出す画面（Files か Changes）。
  private var emptyScreen: EditorEmptyView.Screen {
    group?.editor.screen == .changes ? .changes : .files
  }

  // MARK: - 本体の diff を整合させる

  /// diff `key` を、その種類の画面の個別として開き、左の列でその行を選んで見える所へ送る（行がまだ一覧に無ければ、行が
  /// できたときに。Changes で行の無いファイルなら、選択を外す）。保持している一覧は、そのファイルの戻り先ならキャッシュとして
  /// 残す（戻り先は固定しない）。画面は選ばない。テキスト面を作れなければ `EditorSurfaceError.noMetalDevice` で失敗する。
  func openDiff(_ key: EditorDiff.Key) throws {
    try openDiff(key, returnTo: .dynamic(keeping: returnList(of: key)))
  }

  /// diff `key` を個別として開き、戻り先の扱い（固定か動的キャッシュか）を `target` に合わせる。
  func openDiff(_ key: EditorDiff.Key, returnTo target: EditorSession.DiffReturn) throws {
    guard let group else { return }
    try group.editor.openDiff(key, returnTo: target)
    revealRow(of: key)
    if diffAwaitingRow != nil {
      switch key.kind {
      case .workingTree, .staged, .allChanges: scm.select(nil)
      case .pullRequest, .commit: break
      }
    }
  }

  /// 個別 `key` の戻り先の一覧（PR はその PR の概要の一覧、Changes はソース管理の規則）。
  func returnList(of key: EditorDiff.Key) -> DiffListID? {
    switch key.kind {
    case .pullRequest(let state): .pullRequestOverview(state)
    case .commit(let commit): .commit(oid: commit.oid, origin: commit.origin)
    case .workingTree, .staged, .allChanges: ScmBodyRules.returnList(of: key, in: scm.changes)
    }
  }

  /// 一覧 `id` を本体に出す（画面は選ばない）。出せない一覧（変更の総件数が 0 件のとき）なら差分の表示を閉じる。先頭の帯は、
  /// 区分の一覧で同じ識別の一覧を保持していなければ作る。面の並びを作れなければ `EditorSurfaceError.noMetalDevice` で失敗する。
  func showScmList(_ id: DiffListID) throws {
    guard let group else { return }
    let session = group.editor
    guard ScmBodyRules.canShow(id, in: scm.changes) else {
      session.closeDiff(in: id.slot)
      return
    }
    let lead: ScmListLead? =
      switch id {
      case .allChanges, .pullRequestOverview, .commit: nil
      case .section(let section) where session.heldDiffList(in: id.slot)?.id != id:
        ScmListLead(
          section: section, changes: { [weak self] in self?.scm.changes ?? .empty },
          language: { [weak self] in self?.localization.language ?? .systemDefault },
          perform: { [weak self] control in self?.scm.performBulk(control) },
          showAll: { [weak self] in self?.openScmList(.allChanges, .browse) })
      case .section: nil
      }
    changesListPendingSync = nil
    _ = try session.showDiffList(
      id, files: ScmBodyRules.files(of: id, root: scm.root, in: scm.changes), lead: lead)
  }

  /// diff `key` の行を左の列の一覧で選び、見える所へ送る。一覧にまだ無ければ、行ができたときに選ぶ。
  private func revealRow(of key: EditorDiff.Key) {
    let revealed =
      switch key.kind {
      case .workingTree, .staged: scm.rowID(of: key).map { scm.reveal($0) } ?? false
      case .allChanges: false
      case .pullRequest(let state):
        pullRequest.state === state && pullRequest.reveal(file: key.path)
      case .commit(let commit):
        switch commit.origin {
        case .changes: scm.commitTree.reveal(.file(oid: commit.oid, path: key.path))
        case .pullRequest(let state):
          pullRequest.state === state
            && pullRequest.commitTree.reveal(.file(oid: commit.oid, path: key.path))
        }
      }
    diffAwaitingRow = revealed ? nil : .diff(key)
  }

  /// 一覧 `id` の行を左の列で選び、見える所へ送る（`expands` ならコミットの行を展開してから）。まだ行の組ができていなければ、
  /// できたときに選ぶ。グラフのコミットを待つのはグラフを読んでいる間だけで、読み終えたグラフに行が無ければ選択を外す（窓の外の
  /// コミットを待ち続けると、後の「さらに表示」で現れたときに選択を奪う）。選べたら true。
  @discardableResult
  func revealListRow(_ id: DiffListID, expands: Bool = false) -> Bool {
    let revealed: Bool
    switch id {
    case .allChanges, .section:
      revealed = ScmBodyRules.row(of: id).map { scm.reveal($0) } ?? false
    case .pullRequestOverview(let state):
      if pullRequest.state === state, !pullRequest.layout.items.isEmpty {
        pullRequest.select(.overview)
        revealed = true
      } else {
        revealed = false
      }
    case .commit(let oid, let origin):
      switch origin {
      case .changes:
        if expands { scm.commitTree.expand(oid) }
        revealed = scm.commitTree.reveal(.commit(oid: oid))
        if !revealed, scm.graph != nil, !scm.isReadingGraph {
          scm.commitTree.select(nil)
          diffAwaitingRow = nil
          return false
        }
      case .pullRequest(let state):
        revealed = pullRequest.state === state && pullRequest.commitTree.reveal(.commit(oid: oid))
      }
    }
    diffAwaitingRow = revealed ? nil : .list(id, expands: expands)
    return revealed
  }

  /// 一覧の行が揃ったら済ませる用事（本体の diff・一覧のための焦点の預かり）を、画面・面の可視性・一覧の行・worktree の
  /// 今の PR に合わせる 1 か所。きっかけは、セッションの変化（画面が替わった・diff が閉じた）・面の可視性の変化・一覧の行の
  /// 組み直し・一覧の状態の変化・worktree の今の PR の答えの変化。
  /// - 焦点を預かっていれば、一覧の状態に合わせて進める（→ `advanceListFocusHold`）。
  /// - PR の保持している一覧や個別の PR が、worktree の今の PR（答えが出ているとき）と違えば閉じる（中身が読めていれば
  ///   続けて新しい PR の概要の一覧を出し直す）。
  /// - 本体に出ているコミットが一覧から外れていれば、履歴（PR はその範囲）から消えたと確定したときだけ閉じる
  ///   （→ `closeRemovedCommits`）。
  /// - 開いた diff や一覧の行を待っていれば、行ができたときに選ぶ（グラフを読み終えて行が無ければ待ちを捨てる）。
  /// - 面が見えていて、画面が Changes で差分の表示が無く、区分の中身が今の status に追いついていれば、既定の一覧を出し、その
  ///   見出しを選ぶ。画面が PR で差分の表示が無く、PR の中身が読めていれば、概要の一覧を出す。Changes のグラフタブ（git
  ///   管理外と分かっていれば出さない）と PR のコミットタブでは先頭コミットの一覧を出し、出せたときだけ詳細を読み込んで展開する
  ///   （読み込みの確定は本体の整合を同期で呼び戻すことがあり、一覧を出す前に読み込むと、呼び戻された整合が同じ一覧をまた
  ///   出そうとして再入が止まらない）。画面は選ばず、焦点も動かさない。
  func reconcileWithLists() {
    advanceListFocusHold()
    guard let group else { return }
    let session = group.editor
    if hasPullRequestAnswer {
      let switched = pullRequest.consumePullRequestSwitch()
      let stale = session.pullRequestState.map { $0 !== pullRequest.state } ?? false
      let orphaned = pullRequest.state == nil && session.diffMode(on: .pullRequest) != .primary
      if stale || orphaned || switched, session.resetDiffs(on: .pullRequest) {
        return
      }
    }
    if closeRemovedCommits(in: session) { return }
    if !scm.changesArePending, let held = session.heldDiffList(in: .changes),
      !ScmBodyRules.canShow(held.id, in: scm.changes)
    {
      session.closeDiff(in: .changes)
      return
    }
    reconcileAwaitingRow(in: session)
    reconcileAutoOpenedLists(in: session)
  }

  private func reconcileAwaitingRow(in session: EditorSession) {
    guard let awaiting = diffAwaitingRow else { return }
    switch awaiting {
    case .diff(let key):
      if session.diff(in: key.kind.slot)?.id == key {
        revealRow(of: key)
      } else {
        diffAwaitingRow = nil
      }
    case .list(let id, let expands):
      if session.diff(in: id.slot) == nil, session.heldDiffList(in: id.slot)?.id == id {
        revealListRow(id, expands: expands)
      } else {
        diffAwaitingRow = nil
      }
    }
  }

  private func reconcileAutoOpenedLists(in session: EditorSession) {
    guard isFaceVisible else { return }
    if session.screen == .changes {
      switch session.diffMode(on: .changes) {
      case .primary:
        if session.diffList(in: .changes) == nil, !scm.changesArePending,
          let id = ScmBodyRules.defaultList(scm.changes),
          (try? showScmList(id)) != nil
        {
          revealListRow(id)
        }
      case .commits:
        if session.diffList(in: .changesCommit) == nil, scm.isManaged != false,
          let first = scm.graph?.commits.first,
          (try? showCommitList(oid: first.oid, origin: .changes)) != nil
        {
          commitDetails.load(first.oid)
          scm.commitTree.expand(first.oid)
          revealListRow(.commit(oid: first.oid, origin: .changes))
        }
      }
    }
    if session.screen == .pullRequest {
      switch session.diffMode(on: .pullRequest) {
      case .primary:
        if session.diffList(in: .pullRequest) == nil,
          let state = pullRequest.state, state.content != nil,
          (try? showPullRequestOverviewList(of: state)) != nil
        {
          revealListRow(.pullRequestOverview(state))
        }
      case .commits:
        if session.diffList(in: .pullRequestCommit) == nil,
          let state = pullRequest.state, let first = state.content?.commits.first,
          (try? showCommitList(oid: first.oid, origin: .pullRequest(state))) != nil
        {
          commitDetails.load(first.oid)
          pullRequest.commitTree.expand(first.oid)
          revealListRow(.commit(oid: first.oid, origin: .pullRequest(state)))
        }
      }
    }
  }

  /// worktree の今の PR の答えが出ている（読んでいる最中でない）。
  private var hasPullRequestAnswer: Bool {
    if case .reading = pullRequest.pullRequest.answer { return false }
    return true
  }
}
