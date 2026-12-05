import AppKit
import SwiftUI

/// PR のパネルとレビューのポップアップの結線——行から PR の diff か概要を本体に出す・ツリーかリストかのアプリ全体の選択・
/// 焦点・パネルの中のキー（列の ⌘↑）・未送信のコメントの行と、概要の未解決のスレッドの行からその場所へ移る。
extension EditorPaneView {
  static func pullRequestList(_ panel: PrPanel) -> RowList<PrListSource> {
    RowList(source: PrListSource(panel: panel), rowHeight: Theme.Layout.editorRow)
  }

  static func pullRequestCommitList(_ panel: PrPanel) -> RowList<PrCommitListSource> {
    RowList(source: PrCommitListSource(panel: panel), rowHeight: Theme.Layout.editorPrCommitNoteRow)
  }

  /// 概要の host（中身は `wirePullRequest` と環境を配るたびに、今の PR のパネルと環境で作り直す）。
  static func overviewHost(_ panel: PrPanel) -> NSHostingView<PrOverviewRoot> {
    NSHostingView(
      rootView: PrOverviewRoot(
        panel: panel, localization: LocalizationStore(language: .systemDefault),
        fontResolver: ChromeFontResolver()))
  }

  /// 概要の host の中身。ボタンの外を押すと、面が焦点を取る。
  func overviewRoot() -> PrOverviewRoot {
    PrOverviewRoot(
      panel: pullRequest, localization: localization, fontResolver: fontResolver,
      onPress: { [weak self] in self?.focusEditor() })
  }

  func wirePullRequest() {
    overviewHost.rootView = overviewRoot()
    pullRequest.onOpenDiff = { [weak self] key, opening in self?.openScmDiff(key, opening) }
    pullRequest.onShowOverview = { [weak self] in self?.showOverview() }
    pullRequest.onRevealThread = { [weak self] in
      self?.reveal(path: $0.path, thread: $0.thread, comment: $0.comment)
    }
    pullRequest.onPullRequestChange = { [weak self] in
      self?.syncPullRequestDiffPath()
      self?.reviewPopup.pullRequestDidChange()
      self?.reconcileWithLists()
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

  /// PR のパネルへ、本体の PR の diff のファイル（worktree の今の PR の diff のときだけ）を写す——絞り込みに掛けずに残す行。
  func syncPullRequestDiffPath() {
    let diff = group?.editor.diff(on: .pullRequest)
    guard case .pullRequest(let state)? = diff?.id.kind, state === pullRequest.state else {
      pullRequest.diffPath = nil
      return
    }
    pullRequest.diffPath = diff?.id.path
  }

  /// 本体を PR の概要にし（PR の diff を閉じる）、左の列で「概要」の行を選ぶ。焦点は動かさない。
  func showOverview() {
    pullRequest.select(.overview)
    group?.editor.closeDiff(on: .pullRequest)
  }

  /// 焦点が PR のパネルの列にあるか（列のために面が預かっている焦点を含む）。
  var focusIsInPullRequest: Bool {
    showsPullRequest && focusIsInSidebar
      && (pullRequest.isListFocused || heldListFocus == .pullRequest)
  }

  /// ファイル `path` のスレッド `thread` のコメント `comment` の場所へ移る——そのパスの PR の diff を、左の列の行を Enter で
  /// 開くのと同じ口で開き（行を選び、本文へ焦点を移す）、コメントの層に、そのスレッドを開いて、置いたらその行と
  /// コメント `comment` を見せるよう頼む。
  private func reveal(path: String, thread: String, comment: String) {
    guard let key = pullRequest.diffKey(of: path) else { return }
    if pullRequest.reveal(file: path) {
      pullRequest.openSelection(.commit)
    } else {
      openScmDiff(key, .commit)
    }
    guard let diffList, diffList.files.contains(key) else { return }
    diffList.reveal(.thread(thread, comment: comment), in: key)
  }
}
