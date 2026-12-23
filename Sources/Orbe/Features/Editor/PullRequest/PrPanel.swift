import AppKit

/// PR のパネルの面ごとの状態——worktree の今の PR（`BranchPullRequest`）を見ること、左の列の切り替え（変更ファイルか
/// コミットか）、変更ファイルの列とコミットの列の行の組、フォルダの開閉、絞り込み、選択、列の焦点、概要の開閉。PR の事実
/// （どの PR か・中身・確認済み・両端）は 2 つの状態が持ち、ここは見せ方だけ。
///
/// 面が見えている間（`isTracking`）は worktree の今の PR がどの PR かを追い（上のバーの番号）、PR の画面を出している間
/// （`isShown`。左の列を閉じていても）は PR の中身も読む——GitHub に問い合わせるのは、このどちらかの間だけ。変更ファイルの
/// 列の行は、PR の中身・ツリーかリストか・開閉・絞り込み・本体の PR の diff のファイルで決まり、そのどれかが変わったときに
/// 1 か所（`rebuild`）で組み直す（確認済みとコメントの数は、絞り込みの条件に使う間だけ元になる。描くときは状態から読む）。
/// 選択は常に見えている行にある——組み直した後に選んでいた行が無ければ、そこで選び直す。切り替え・開閉・絞り込み・選択・
/// 概要の開閉は面ごとで永続せず、PR が替わると既定に戻る。ツリーかリストかはアプリ全体で 1 つ（`EditorSidebarState`）。
@MainActor @Observable
final class PrPanel {
  /// 左の列の切り替え。
  enum Tab {
    case files
    case commits
  }

  /// 根（正準形）。
  let root: String
  /// worktree の今の PR。
  let pullRequest: BranchPullRequest
  /// コミットタブの共有コミットツリーモデル。
  let commitTree: CommitTreeModel
  private(set) var tab = Tab.files
  /// 概要の「説明を表示」と「すべて表示」（チェックの一覧）が開いている。
  var isDescriptionOpen = false
  var isChecksOpen = false
  private(set) var filter = PrFilter()
  /// フォルダの開閉——絞り込んでいない間の畳んだフォルダと、絞り込みの間だけの畳んだフォルダ（条件が変わると空になる）。
  private(set) var closedFolders: Set<String> = []
  private(set) var filterClosedFolders: Set<String> = []
  /// 本体に出ている PR の diff のファイル（絞り込みに掛けずに残す）。
  var diffPath: String? {
    didSet { if diffPath != oldValue { rebuild() } }
  }
  /// 今の変更ファイルの列の行の組（PR が無い・中身がまだ無ければ空）。
  private(set) var layout = PrLayout.empty
  private(set) var selection: PrRowID?
  /// 変更ファイルの列に焦点がある。
  private(set) var isFilesListFocused = false
  /// 絞り込みの欄に焦点がある。
  var isFilterFocused = false
  /// 変更ファイルの列へ焦点を入れる要求（当てたら外す）。
  private(set) var filesFocusRequest = false
  /// アクティブなタブの列（変更ファイル列またはコミット列）に焦点がある。
  var isListFocused: Bool { tab == .commits ? commitTree.isFocused : isFilesListFocused }
  /// アクティブなタブの列へ焦点を入れる要求がある。
  var focusRequest: Bool { tab == .commits ? commitTree.wantsFocus : filesFocusRequest }

  /// UI からタブの切替が要求された（pane がセッションへ反映する）。
  @ObservationIgnored var onSelectTab: (Tab) -> Void = { _ in }
  /// 列が消える直前（行の組が空になる。まだ窓に居るうち）。焦点がパネルの列にあれば、面の本文へ移す。
  @ObservationIgnored var onFocusWillClose: () -> Void = {}
  /// 行の diff を開く。
  @ObservationIgnored var onOpenDiff: (EditorDiff.Key, ScmPanel.Opening) -> Void = { _, _ in }
  /// 変更ファイルの行（根からの相対パス）の右クリックのメニュー（nil なら出さない）。
  @ObservationIgnored var fileMenu: (String) -> NSMenu? = { _ in nil }
  /// 本体を概要にする（PR の diff を閉じる）。
  @ObservationIgnored var onShowOverview: () -> Void = {}
  /// 概要の未解決のスレッドの、今の diff に置ける行の「表示」を押した（面が、そのファイルの差分を開いてスレッドを見せる）。
  @ObservationIgnored var onRevealThread: (PullRequestState.UnresolvedThread) -> Void = { _ in }
  /// worktree の今の PR が替わった・その PR の状態が変わった（行の組を組み直した後）。
  @ObservationIgnored var onPullRequestChange: () -> Void = {}
  /// 列の状態（`listState`）が変わった（変わった後の main の回で知らせる）。
  @ObservationIgnored var onListStateChange: () -> Void = {}
  /// 変更ファイルをツリーで見せるか（アプリ全体の選択を読む）と、ツリーかリストかを選んだ（アプリ全体の選択へ書く）。
  @ObservationIgnored var filesAsTree: () -> Bool = { true }
  @ObservationIgnored var onViewAsTree: (Bool) -> Void = { _ in }
  /// URL をブラウザで開く。
  @ObservationIgnored var onOpenURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
  /// キーで行へ動いたときの開きの間引き。
  @ObservationIgnored let navigation = RowNavigationThrottle()
  /// 変更ファイル列とコミット列のそれぞれの再構築元と、変更ファイル列を組み直した回数。
  @ObservationIgnored private var builtFilesFrom: FilesLayoutKey?
  @ObservationIgnored private var builtCommitsFrom: CommitLayoutKey?
  private var builtVersion = 0
  /// 見せ方を合わせている PR ごとの状態（替わったら見せ方を既定に戻す）。
  @ObservationIgnored private var shownState: ObjectIdentifier?
  /// 直近の非 `.reading` な答えだった PR の識別と、確定済み PR の切替検知フラグ。
  @ObservationIgnored private var settledState: ObjectIdentifier?
  @ObservationIgnored private var didSwitchPullRequest = false

  private struct FilesLayoutKey: Equatable {
    let stateID: ObjectIdentifier?
    let content: GitHubPullRequestContent?
    let asTree: Bool
    let closedFolders: Set<String>
    let filter: PrFilter
    let keep: String?
    /// 絞り込みの条件に使う間だけの、確認済みの版とファイルごとのコメントの数。
    let viewedVersion: Int?
    let commentCounts: [String: Int]?
  }

  private struct CommitLayoutKey: Equatable {
    let stateID: ObjectIdentifier?
    let commits: [GitHubPullRequestContent.Commit]?
    let commitCount: Int?
  }

  /// 面が見えている間 true。立てると worktree の今の PR がどの PR かを追い始め、知らせを受ける。下ろすとやめる（先に
  /// `isShown` を下ろす）。
  @ObservationIgnored var isTracking = false {
    didSet {
      guard isTracking != oldValue else { return }
      if isTracking {
        pullRequest.addObserver(self)
        pullRequest.beginTracking()
        rebuild()
      } else {
        pullRequest.removeObserver(self)
        pullRequest.endTracking()
      }
    }
  }

  /// PR の画面を出している間 true（追っている間だけ）。立てると PR の中身も読んで行を組み、下ろすと中身を読むのをやめる。
  @ObservationIgnored var isShown = false {
    didSet {
      guard isShown != oldValue else { return }
      if isShown {
        pullRequest.beginWatching()
        rebuild()
      } else {
        pullRequest.endWatching()
        panelDidHide()
      }
    }
  }

  init(root: String, source: PullRequestSource, commitDetails: CommitDetailStore? = nil) {
    self.root = root
    pullRequest = BranchPullRequest.shared(for: root, source: source)
    commitTree = CommitTreeModel(details: commitDetails ?? CommitDetailStore(root: root))
    navigation.open = { [weak self] in self?.openSelection(.browse) }
    observeListState(listState)
  }

  /// 今の PR の状態（PR があるときだけ）。
  var state: PullRequestState? { pullRequest.state }

  /// 変更ファイルをツリーで見せるか。
  var asTree: Bool { filesAsTree() }

  /// 非 `.reading` な答えで PR が替わった・無くなったことを 1 回だけ消費する。
  func consumePullRequestSwitch() -> Bool {
    guard didSwitchPullRequest else { return false }
    didSwitchPullRequest = false
    return true
  }

  // MARK: - 行

  /// 変更ファイル列とコミット列のそれぞれを、元が変わっていれば独立に組み直す。
  /// 中身が空になるときは列が消える直前に知らせ、両タブの間引き・焦点と要求を落とす。PR が替われば見せ方と両列の間引きと
  /// `commitTree` のデータだけを初期化し（タブと焦点状態は触れない）、両列の再構築元を無効化する。
  func rebuild() {
    let hadRows = !layout.items.isEmpty || commitTree.hasSelectableRows
    let previousFilesEmpty = layout.items.isEmpty
    let content = state?.content
    if content == nil {
      if hadRows { onFocusWillClose() }
      panelDidHide()
    }
    let reset = resetIfPullRequestChanged()
    updateSettledPullRequest()
    if reset {
      builtFilesFrom = nil
      builtCommitsFrom = nil
    }
    rebuildFiles(content, reset: reset, previousFilesEmpty: previousFilesEmpty)
    rebuildCommits(content)
  }

  private func rebuildFiles(
    _ content: GitHubPullRequestContent?, reset: Bool, previousFilesEmpty: Bool
  ) {
    let key = filesLayoutKey(content)
    guard key != builtFilesFrom else { return }
    builtFilesFrom = key
    let previous = layout
    layout = content.map { buildLayout($0, key) } ?? .empty
    builtVersion += 1
    if previousFilesEmpty || reset, !layout.items.isEmpty, selection == nil, diffPath == nil {
      selection = .overview
    }
    guard let selection, layout.index[selection] == nil else { return }
    self.selection = layout.reselect(selection, from: previous) { [self] row in
      if case .folder(_, _, _, let isOpen, _) = layout.items[row] { !isOpen } else { false }
    }
  }

  private func rebuildCommits(_ content: GitHubPullRequestContent?) {
    let key = CommitLayoutKey(
      stateID: state.map(ObjectIdentifier.init), commits: content?.commits,
      commitCount: content?.commitCount)
    guard key != builtCommitsFrom else { return }
    builtCommitsFrom = key
    guard let content else {
      commitTree.setCommits([], leadingNote: nil, hasMore: false)
      return
    }
    let summaries = content.commits.map {
      CommitSummary(
        oid: $0.oid, subject: $0.headline, author: $0.author, authoredAt: $0.authoredAt,
        isMerge: $0.isMerge, isUnpushed: false)
    }
    let hidden = content.commitCount - content.commits.count
    commitTree.setCommits(
      summaries, leadingNote: hidden > 0 ? .olderCommits(hidden) : nil, hasMore: false)
  }

  private func filesLayoutKey(_ content: GitHubPullRequestContent?) -> FilesLayoutKey {
    FilesLayoutKey(
      stateID: state.map(ObjectIdentifier.init), content: content, asTree: asTree,
      closedFolders: filter.isActive ? filterClosedFolders : closedFolders, filter: filter,
      keep: filter.isActive ? diffPath : nil,
      viewedVersion: filter.unviewedOnly ? state?.viewedVersion : nil,
      commentCounts: filter.commentedOnly ? state?.placements.commentCounts : nil)
  }

  private func buildLayout(_ content: GitHubPullRequestContent, _ key: FilesLayoutKey) -> PrLayout {
    let files = state?.changedFiles ?? .empty
    let viewed = state?.viewedSnapshot
    let counts = state?.placements.commentCounts ?? [:]
    let filter = key.filter
    return PrLayout.build(
      files.order(asTree: key.asTree).files, asTree: key.asTree,
      matches: { file in
        if filter.unviewedOnly, viewed?.contains(file.path) == true { return false }
        if filter.commentedOnly, counts[file.path, default: 0] == 0 { return false }
        guard !filter.text.isEmpty else { return true }
        let name = (file.path as NSString).lastPathComponent
        return name.range(of: filter.text, options: .caseInsensitive) != nil
      }, keep: key.keep, isClosed: key.closedFolders.contains)
  }

  /// worktree の今の PR の状態が替わっていれば、見せ方と両列の間引きと `commitTree` のデータを既定に戻す（タブは変えない。
  /// 前の PR の列で待っている開きを新しい PR へ持ち越さない）。
  private func resetIfPullRequestChanged() -> Bool {
    let current = state.map(ObjectIdentifier.init)
    guard current != shownState else { return false }
    let hadState = shownState != nil
    shownState = current
    guard hadState else { return false }
    filter = PrFilter()
    closedFolders = []
    filterClosedFolders = []
    selection = nil
    isDescriptionOpen = false
    isChecksOpen = false
    navigation.drop()
    commitTree.reset()
    return true
  }

  /// 非 `.reading` の答えでのみ確定済み PR の識別を比べ、別 PR への切替や PR 消失を検知する。
  private func updateSettledPullRequest() {
    if case .reading = pullRequest.answer { return }
    let current = state.map(ObjectIdentifier.init)
    if settledState != nil, current != settledState {
      didSwitchPullRequest = true
    }
    settledState = current
  }

  /// 列が読み直す版——行の組・確認済み・ファイルごとのコメントの数が変わるたびに変わる（確認済みとコメントの数は行を
  /// 組み直さず、見えている行を描き直す）。
  var rowsVersion: Int {
    var hasher = Hasher()
    hasher.combine(builtVersion)
    hasher.combine(state.map(ObjectIdentifier.init))
    hasher.combine(state?.viewedVersion)
    hasher.combine(state?.placements.commentCounts)
    return hasher.finalize()
  }

  /// 絞り込みに合うファイルが 1 つも無い（本体のファイルを残しているだけの間を含む）。
  var matchesNothing: Bool { filter.isActive && layout.matchCount == 0 }

  // MARK: - 切り替え・絞り込み

  /// pane からタブの反映を受ける（切替直前の状態クリアは `willChangeTab()` が先に済ませる）。
  func applyTab(_ next: Tab) {
    guard next != tab else { return }
    tab = next
  }

  /// タブ切替直前に、両タブの間引き・焦点状態・焦点要求を一括クリアする（パネルが隠れたときと同じ）。
  func willChangeTab() {
    panelDidHide()
  }

  /// 絞り込みの字を `text` にする。
  func setFilterText(_ text: String) {
    update { $0.text = text }
  }

  func toggleUnviewedOnly() {
    update { $0.unviewedOnly.toggle() }
  }

  func toggleCommentedOnly() {
    update { $0.commentedOnly.toggle() }
  }

  /// 絞り込みの条件を変える。条件が変われば、絞り込みの間の開閉を全部開いた形に戻す（条件を全部外すと、絞り込む前の開閉に
  /// 戻る）。
  private func update(_ change: (inout PrFilter) -> Void) {
    var next = filter
    change(&next)
    guard next != filter else { return }
    filter = next
    filterClosedFolders = []
    rebuild()
  }

  // MARK: - 開閉・選択・焦点

  /// 行 `row`（フォルダ）の開閉を切り替える——開いていれば、いちばん深いパスを畳み、畳んでいれば、覆っている段をどれも開く。
  func toggleFolder(at row: Int, in layout: PrLayout) {
    guard row < layout.items.count,
      case .folder(let path, let names, _, let isOpen, _) =
        layout.items[row]
    else { return }
    let covered = PrLayout.coveredPaths(path, levels: names.count)
    if filter.isActive {
      if isOpen { filterClosedFolders.insert(path) } else { filterClosedFolders.subtract(covered) }
    } else {
      if isOpen { closedFolders.insert(path) } else { closedFolders.subtract(covered) }
    }
    rebuild()
  }

  func select(_ id: PrRowID?) {
    selection = id
  }

  /// 変更ファイル `path` の行の祖先のフォルダを開いて組み直し、行が組に在れば選ぶ（中身がまだ無い・変更ファイルに無い・
  /// 絞り込みで外れていれば選ばない）。選んだら true。
  func reveal(file path: String) -> Bool {
    for case .folder(let folder) in PrLayout.ancestors(of: .file(path)) {
      closedFolders.remove(folder)
      filterClosedFolders.remove(folder)
    }
    rebuild()
    guard layout.index[.file(path)] != nil else { return false }
    selection = .file(path)
    return true
  }

  func requestFocus() {
    if tab == .commits {
      commitTree.requestFocus()
    } else {
      filesFocusRequest = true
    }
  }

  func focusRequestDidApply() { filesFocusRequest = false }

  /// 列へ焦点を入れる要求が残っていれば取り消す。
  func cancelFocusRequest() {
    if filesFocusRequest { filesFocusRequest = false }
    commitTree.cancelFocusRequest()
  }

  func focusDidChange(_ focused: Bool) {
    if !focused { navigation.drop() }
    isFilesListFocused = focused
  }

  /// パネルが隠れた。両タブの待っている開き・焦点・焦点の要求を捨てる。
  func panelDidHide() {
    navigation.drop()
    if isFilesListFocused { isFilesListFocused = false }
    if isFilterFocused { isFilterFocused = false }
    if filesFocusRequest { filesFocusRequest = false }
    commitTree.panelDidHide()
  }
}
