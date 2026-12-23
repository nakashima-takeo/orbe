import AppKit
import OrbeEditorCore
import SwiftUI

/// PR のパネルとレビューのポップアップの結線——行から PR の diff か概要の一覧を本体に出す・ツリーかリストかのアプリ全体の選択・
/// 焦点・パネルの中のキー（列の ⌘↑）・未送信のコメントの行と、概要の未解決のスレッドの行からその場所へ移る。
extension EditorPaneView {
  /// PR の概要の一覧へ最後に同期させた一覧・PR の状態とファイル列・確認済みの版。
  /// `list`・`state` を弱参照で持ち、解放後のアドレス再利用による新規一覧との誤一致を防ぐ。
  struct PullRequestOverviewSync {
    weak var list: EditorDiffList?
    weak var state: PullRequestState?
    var filesVersion: Int
    var asTree: Bool
    var root: String
    var viewedVersion: Int

    func matchesFiles(
      list: EditorDiffList, state: PullRequestState, filesVersion: Int, asTree: Bool, root: String
    ) -> Bool {
      self.list === list && self.state === state && self.filesVersion == filesVersion
        && self.asTree == asTree && self.root == root
    }

    func matchesViewed(list: EditorDiffList, state: PullRequestState, viewedVersion: Int) -> Bool {
      self.list === list && self.state === state && self.viewedVersion == viewedVersion
    }
  }

  /// PR コミットの自動再読込を最後に走らせた `bounds == .ready` の組（`state` は弱参照でアドレス再利用を防ぐ）。
  struct PullRequestReadyBounds {
    weak var state: PullRequestState?
    let ends: PullRequestState.Ends

    func matches(state: PullRequestState, ends: PullRequestState.Ends) -> Bool {
      self.state === state && self.ends == ends
    }
  }

  static func pullRequestList(_ panel: PrPanel) -> RowList<PrListSource> {
    RowList(source: PrListSource(panel: panel), rowHeight: Theme.Layout.editorRow)
  }

  /// PR の案内の host（中身は `wirePullRequest` と環境を配るたびに、今の PR のパネルと環境で作り直す）。
  static func pullRequestNoticeHost(_ panel: PrPanel) -> NSHostingView<PrNoticeRoot> {
    NSHostingView(
      rootView: PrNoticeRoot(
        panel: panel, localization: LocalizationStore(language: .systemDefault),
        fontResolver: ChromeFontResolver()))
  }

  /// PR の案内の host の中身。ボタンの外を押すと、面が焦点を取る。
  func pullRequestNoticeRoot() -> PrNoticeRoot {
    PrNoticeRoot(
      panel: pullRequest, localization: localization, fontResolver: fontResolver,
      onPress: { [weak self] in self?.focusEditor() })
  }

  func wirePullRequest() {
    pullRequestNoticeHost.rootView = pullRequestNoticeRoot()
    pullRequest.onSelectTab = { [weak self] tab in self?.selectPullRequestTab(tab) }
    pullRequest.commitTree.onOpenCommit = { [weak self] oid, opening in
      guard let self, let state = pullRequest.state else { return }
      openCommitList(oid: oid, origin: .pullRequest(state), opening: opening)
    }
    pullRequest.commitTree.onOpenFile = { [weak self] oid, file, opening in
      guard let self, let state = pullRequest.state else { return }
      openCommitFile(oid: oid, file: file, origin: .pullRequest(state), opening: opening)
    }
    pullRequest.commitTree.menu = { [weak self] commit in
      guard let self, let state = pullRequest.state else { return nil }
      return commitMenu(commit, origin: .pullRequest(state))
    }
    pullRequest.onOpenDiff = { [weak self] key, opening in self?.openScmDiff(key, opening) }
    pullRequest.fileMenu = { [weak self] path in self?.pullRequestFileMenu(path) }
    pullRequest.onShowOverview = { [weak self] in self?.showOverview() }
    pullRequest.onRevealThread = { [weak self] in
      self?.reveal(path: $0.path, thread: $0.thread, comment: $0.comment)
    }
    pullRequest.onPullRequestChange = { [weak self] in
      self?.syncPullRequestDiffPath()
      self?.reviewPopup.pullRequestDidChange()
      self?.reconcileWithLists()
      self?.syncCommitTrees()
      self?.syncPullRequestOverviewList()
      self?.reloadIncompletePrCommitsIfBoundsReady()
      self?.refreshCurrentItem()
      self?.onPullRequestChange()
    }
    pullRequest.onListStateChange = { [weak self] in self?.reconcileWithLists() }
    pullRequest.onFocusWillClose = { [weak self] in
      guard let self, focusIsInPullRequest || pullRequest.isFilterFocused else { return }
      reclaimSidebarFocus()
    }
    pullRequest.filesAsTree = { [weak self] in self?.sidebar.pullRequestFilesAsTree ?? true }
    pullRequest.onViewAsTree = { [weak self] asTree in
      self?.sidebar.setPullRequestFilesAsTree(asTree)
      self?.syncPullRequestOverviewList()
    }
    reviewPopup.onReveal = { [weak self] in
      self?.reveal(path: $0.path, thread: $0.thread, comment: $0.id)
    }
  }

  /// 左列のタブ（「変更ファイル」↔「コミット」）を切り替える要求をセッションへ書く。
  func selectPullRequestTab(_ tab: PrPanel.Tab) {
    guard let session = group?.editor else { return }
    session.selectDiffMode(tab == .commits ? .commits : .primary, on: .pullRequest)
  }

  /// `state.bounds` が新たな `(state, ends)` で `.ready` へ遷移した直後だけ、未完了の PR コミットを手元の git から読み直す。
  func reloadIncompletePrCommitsIfBoundsReady() {
    guard let state = pullRequest.state, case .ready(let ends, _) = state.bounds else { return }
    guard lastReadyBounds?.matches(state: state, ends: ends) != true else { return }
    lastReadyBounds = PullRequestReadyBounds(state: state, ends: ends)
    pullRequest.commitTree.reloadIncomplete()
  }

  /// PR のパネルが見えている（左の列が開いていて、PR のパネルを出している）。
  var showsPullRequest: Bool { sidebar.isOpen && shell.panel == .pullRequest }

  /// PR のパネルの中のキー——列の ⌘↑ は、選択に依らず、レビューのポップアップを開くよう頼む（開けなければ何もしない）。
  /// 扱ったら true。
  func handlePullRequestKey(_ event: NSEvent) -> Bool {
    guard focusIsInPullRequest else { return false }
    guard event.modifierFlags.intersection([.command, .option, .control, .shift]) == [.command],
      event.specialKey == .upArrow
    else { return false }
    reviewPopup.requestOpen()
    return true
  }

  /// PR のパネルへ、本体の PR 変更ファイルタブ側の個別の diff のファイル（worktree の今の PR の diff のときだけ）を写す——絞り込みに掛けずに残す行。
  func syncPullRequestDiffPath() {
    let diff = group?.editor.diff(in: .pullRequest)
    guard case .pullRequest(let state)? = diff?.id.kind, state === pullRequest.state else {
      pullRequest.diffPath = nil
      return
    }
    pullRequest.diffPath = diff?.id.path
  }

  /// PR `state` の概要と全変更ファイルの一覧を本体に出す（画面は選ばない）。同じ PR の一覧を保持していれば位置と区画ごとの
  /// 状態を残したまま出し直し、無ければ先頭に概要の絵を添えて作る。中身がまだ読めていなければ何もしない。
  @discardableResult
  func showPullRequestOverviewList(of state: PullRequestState) throws -> EditorDiffList? {
    guard let session = group?.editor, state.content != nil else { return nil }
    let id = DiffListID.pullRequestOverview(state)
    let lead: (any EditorDiffLead)? =
      session.heldDiffList(in: .pullRequest)?.id == id
      ? nil : PrOverviewZone(panel: pullRequest, state: state, language: session.surfaces.language)
    return try session.showDiffList(id, files: pullRequestOverviewFiles(of: state), lead: lead)
  }

  /// PR `state` の概要の一覧を本体に出し、左の列で「概要」の行を選び、PR の画面を選ぶ（列の外から開く入口）。出せなければ
  /// beep し、画面を選ばない。
  func openPullRequestOverview(_ state: PullRequestState, _ opening: ScmPanel.Opening) {
    guard let group else { return }
    do {
      guard try showPullRequestOverviewList(of: state) != nil else { return }
    } catch {
      NSSound.beep()
      return
    }
    revealListRow(.pullRequestOverview(state))
    group.editor.selectScreen(.pullRequest)
    focusBodyIfAsked(opening)
  }

  /// 本体を PR の概要の一覧にし（中身が無ければ差分の表示を閉じて案内へ）、左の列で「概要」の行を選ぶ。焦点は動かさない。
  func showOverview() {
    pullRequest.select(.overview)
    guard let state = pullRequest.state, state.content != nil else {
      group?.editor.closeDiff(in: .pullRequest)
      return
    }
    if (try? showPullRequestOverviewList(of: state)) == nil { NSSound.beep() }
  }

  /// 本体に出ている PR の概要の一覧を、変更ファイルの列・ツリーかリストかの順・確認済みに追従させる。
  func syncPullRequestOverviewList() {
    guard let session = group?.editor,
      let held = session.heldDiffList(in: .pullRequest),
      case .pullRequestOverview(let state) = held.id,
      diffList === held.list
    else { return }
    syncPullRequestOverviewList(held.list, of: state)
  }

  /// 概要の一覧 `list` を PR `state` の変更ファイルの列・並び順・確認済みへ同期させ、無効になった保留中の見せる頼みを
  /// 破棄してから、列に入った保留を再開する。ファイル列と確認済みの元が前回と同じなら再同期を O(1) で省く。
  func syncPullRequestOverviewList(_ list: EditorDiffList, of state: PullRequestState) {
    let filesChanged =
      trackedPullRequestOverview?.matchesFiles(
        list: list, state: state, filesVersion: state.filesVersion, asTree: pullRequest.asTree,
        root: pullRequest.root) != true
    let viewedChanged =
      filesChanged
      || trackedPullRequestOverview?.matchesViewed(
        list: list, state: state, viewedVersion: state.viewedVersion) != true
    if filesChanged || viewedChanged {
      list.perform {
        if filesChanged {
          let files = pullRequestOverviewFiles(of: state)
          if list.files != files { list.setFiles(files) }
        }
        if viewedChanged {
          list.followMarks { state.isViewed($0.path) }
        }
      }
      trackedPullRequestOverview = PullRequestOverviewSync(
        list: list, state: state, filesVersion: state.filesVersion, asTree: pullRequest.asTree,
        root: pullRequest.root, viewedVersion: state.viewedVersion)
    }
    if pullRequest.state !== state || !state.isOpenPullRequest {
      list.endReveal()
    }
    prunePendingReveal(on: list, of: state)
    list.resumePendingRevealIfPresent()
  }

  /// 概要の一覧 `list` に保留中の見せる頼みが残っているとき、PR が今の open な PR でなくなった・対象スレッドが置けないと
  /// 確定した・揃える読みをやめた・両端を求められなかった・版が揃っているのに変更ファイルに含まれないパスであれば破棄する。
  private func prunePendingReveal(on list: EditorDiffList, of state: PullRequestState) {
    guard let pending = list.pendingReveal else { return }
    guard pullRequest.state === state, state.isOpenPullRequest else {
      list.endReveal()
      return
    }
    if state.stoppedAligning || state.boundsFailedForCurrentContent {
      list.endReveal()
      return
    }
    let headsMatched =
      state.content != nil && state.review != nil
      && state.content?.headCommit == state.review?.headCommit
    switch pending.target {
    case .thread(let threadID, _, _):
      if let thread = state.review?.threads.first(where: { $0.id == threadID }) {
        if state.currentPlacement(of: thread) == .unplaceable {
          list.endReveal()
        }
      } else if headsMatched {
        list.endReveal()
      }
    case .line:
      if headsMatched, !state.isReading, !state.isReadingReview,
        !state.changedFiles.contains(pending.key.path)
      {
        list.endReveal()
      }
    }
  }

  /// PR `state` の概要の一覧に並べるファイルの列（左の列の表示と同じ順）。
  private func pullRequestOverviewFiles(of state: PullRequestState) -> [EditorDiff.Key] {
    state.changedFiles.order(asTree: pullRequest.asTree).files.map {
      EditorDiff.Key(root: pullRequest.root, path: $0.path, kind: .pullRequest(state))
    }
  }

  /// 焦点が PR のパネルの列にあるか（列のために面が預かっている焦点を含む）。
  var focusIsInPullRequest: Bool {
    showsPullRequest && focusIsInSidebar
      && (pullRequest.isListFocused || heldListFocus == .pullRequest)
  }

  /// ファイル `path` のスレッド `thread` のコメント `comment` の場所へ移る——概要の一覧を出し、「概要」の行を選び、確認済みへの
  /// 追従を当ててから本文へ焦点を移し、そのファイルのスレッドをなめらかに見せてしばらく強調する。版を揃える読みの途中などで
  /// 一覧にそのファイルがまだ無いときは、一覧の保留として覚え、列に入った時点で送る。
  private func reveal(path: String, thread: String, comment: String) {
    guard let state = pullRequest.state, state.content != nil,
      let key = pullRequest.diffKey(of: path)
    else { return }
    do {
      guard try showPullRequestOverviewList(of: state) != nil else { return }
    } catch {
      NSSound.beep()
      return
    }
    revealListRow(.pullRequestOverview(state))
    group?.editor.selectScreen(.pullRequest)
    syncPullRequestOverviewList()
    layoutSubtreeIfNeeded()
    focusEditor()
    guard let diffList else { return }
    diffList.reveal(
      .thread(thread, comment: comment, highlight: true), in: key, motion: .editorSmooth)
    prunePendingReveal(on: diffList, of: state)
  }
}
