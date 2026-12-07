import AppKit
import OrbeEditorCore
import SwiftUI

/// PR のパネルとレビューのポップアップの結線——行から PR の diff か概要の一覧を本体に出す・ツリーかリストかのアプリ全体の選択・
/// 焦点・パネルの中のキー（列の ⌘↑）・未送信のコメントの行と、概要の未解決のスレッドの行からその場所へ移る。
extension EditorPaneView {
  /// PR の概要の一覧へ最後に同期させたファイル列の元。
  struct PullRequestOverviewFilesKey: Equatable {
    let list: ObjectIdentifier
    let state: ObjectIdentifier
    let filesVersion: Int
    let asTree: Bool
    let root: String
  }

  /// PR の概要の一覧へ最後に追従させた一覧・PR の状態と確認済みの版。
  struct PullRequestViewedKey: Equatable {
    let list: ObjectIdentifier
    let state: ObjectIdentifier
    let version: Int
  }

  static func pullRequestList(_ panel: PrPanel) -> RowList<PrListSource> {
    RowList(source: PrListSource(panel: panel), rowHeight: Theme.Layout.editorRow)
  }

  static func pullRequestCommitList(_ panel: PrPanel) -> RowList<PrCommitListSource> {
    RowList(source: PrCommitListSource(panel: panel), rowHeight: Theme.Layout.editorPrCommitNoteRow)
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
    pullRequest.onOpenDiff = { [weak self] key, opening in self?.openScmDiff(key, opening) }
    pullRequest.onShowOverview = { [weak self] in self?.showOverview() }
    pullRequest.onRevealThread = { [weak self] in
      self?.reveal(path: $0.path, thread: $0.thread, comment: $0.comment)
    }
    pullRequest.onPullRequestChange = { [weak self] in
      self?.syncPullRequestDiffPath()
      self?.reviewPopup.pullRequestDidChange()
      self?.reconcileWithLists()
      self?.syncPullRequestOverviewList()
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

  /// PR のパネルへ、本体の PR の個別の diff のファイル（worktree の今の PR の diff のときだけ）を写す——絞り込みに掛けずに残す行。
  func syncPullRequestDiffPath() {
    let diff = group?.editor.diff(on: .pullRequest)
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
      session.heldDiffList(on: .pullRequest)?.id == id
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
      group?.editor.closeDiff(on: .pullRequest)
      return
    }
    if (try? showPullRequestOverviewList(of: state)) == nil { NSSound.beep() }
  }

  /// 本体に出ている PR の概要の一覧を、変更ファイルの列・ツリーかリストかの順・確認済みに追従させる。
  func syncPullRequestOverviewList() {
    guard let session = group?.editor,
      let held = session.heldDiffList(on: .pullRequest),
      case .pullRequestOverview(let state) = held.id,
      diffList === held.list
    else { return }
    syncPullRequestOverviewList(held.list, of: state)
  }

  /// 概要の一覧 `list` を PR `state` の変更ファイルの列・並び順・確認済みへ同期させる。
  /// ファイル列の元が前回と同じなら配列生成と比較を O(1) で省く。
  func syncPullRequestOverviewList(_ list: EditorDiffList, of state: PullRequestState) {
    let filesKey = PullRequestOverviewFilesKey(
      list: ObjectIdentifier(list), state: ObjectIdentifier(state),
      filesVersion: state.filesVersion, asTree: pullRequest.asTree, root: pullRequest.root)
    let filesKeyChanged = trackedPullRequestOverviewFiles != filesKey
    if filesKeyChanged {
      let files = pullRequestOverviewFiles(of: state)
      if list.files != files { list.setFiles(files) }
      trackedPullRequestOverviewFiles = filesKey
    }
    let viewedKey = PullRequestViewedKey(
      list: ObjectIdentifier(list), state: ObjectIdentifier(state), version: state.viewedVersion)
    if filesKeyChanged || trackedPullRequestViewed != viewedKey {
      list.followMarks { state.isViewed($0.path) }
      trackedPullRequestViewed = viewedKey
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

  /// ファイル `path` のスレッド `thread` のコメント `comment` の場所へ移る——変更ファイルに含まれるパスなら概要の一覧を出し、
  /// 「概要」の行を選び、確認済みへの追従を当ててから本文へ焦点を移し、そのファイルのスレッドをなめらかに見せてしばらく強調する。
  /// 版を揃える読みの途中などで一覧にそのファイルがまだ無いときは、個別の diff を開いてスレッドを見せる。
  private func reveal(path: String, thread: String, comment: String) {
    guard let state = pullRequest.state, state.content != nil,
      let key = pullRequest.diffKey(of: path)
    else { return }
    if state.changedFiles.contains(path) {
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
      if let diffList, diffList.files.contains(key) {
        diffList.reveal(
          .thread(thread, comment: comment, highlight: true), in: key, motion: .editorSmooth)
        return
      }
    }
    openScmDiff(key, .commit)
    layoutSubtreeIfNeeded()
    guard let diffList, diffList.files.contains(key) else { return }
    diffList.reveal(
      .thread(thread, comment: comment, highlight: true), in: key, motion: .editorSmooth)
  }
}
