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
  private(set) var tab = Tab.files
  /// 概要の「説明を表示」と「すべて表示」（チェックの一覧）が開いている。
  var isDescriptionOpen = false
  var isChecksOpen = false
  /// 概要の説明を段の列にしたもの（PR が替わると作り直す）。
  private(set) var pullRequestDescription = PrDescription()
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
  /// 今のコミットの列の行の組。
  private(set) var commitLayout = PrCommitLayout.empty
  private(set) var selection: PrRowID?
  private(set) var isListFocused = false
  /// 絞り込みの欄に焦点がある。
  var isFilterFocused = false
  /// 焦点を入れる要求（当てたら外す）。
  private(set) var focusRequest = false

  /// 列が消える直前（行の組が空になる・コミットへ切り替える。まだ窓に居るうち）。焦点がパネルの列にあれば、面の本文へ移す。
  @ObservationIgnored var onFocusWillClose: () -> Void = {}
  /// 行の diff を開く。
  @ObservationIgnored var onOpenDiff: (EditorDiff.Key, ScmPanel.Opening) -> Void = { _, _ in }
  /// 本体を概要にする（PR の diff を閉じる）。
  @ObservationIgnored var onShowOverview: () -> Void = {}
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
  /// 行の組の元（同じ元なら組み直さない）と、組み直した回数。
  @ObservationIgnored private var builtFrom: LayoutKey?
  private var builtVersion = 0
  /// 見せ方を合わせている PR ごとの状態（替わったら見せ方を既定に戻す）。
  @ObservationIgnored private var shownState: ObjectIdentifier?

  private struct LayoutKey: Equatable {
    let content: GitHubPullRequestContent?
    let asTree: Bool
    let closedFolders: Set<String>
    let filter: PrFilter
    let keep: String?
    /// 絞り込みの条件に使う間だけの、確認済みの版とファイルごとのコメントの数。
    let viewedVersion: Int?
    let commentCounts: [String: Int]?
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

  init(root: String, source: PullRequestSource) {
    self.root = root
    pullRequest = BranchPullRequest.shared(for: root, source: source)
    navigation.open = { [weak self] in self?.openSelection(.browse) }
    observeListState(listState)
  }

  /// 今の PR の状態（PR があるときだけ）。
  var state: PullRequestState? { pullRequest.state }

  /// 変更ファイルをツリーで見せるか。
  var asTree: Bool { filesAsTree() }

  // MARK: - 行

  /// 行の組を、元が変わっていれば組み直し、選んでいた行が無くなっていれば選び直す——畳んで隠れたなら見えている祖先の
  /// フォルダへ、消えたなら変更ファイルの行の同じ位置の行へ（開かない）。PR が替わっていれば、先に見せ方を既定に戻す。
  /// 行の組が空になる（PR が無くなった・替わって中身がまだ無い）と列が消えるので、その前に知らせ、当てる列の無い焦点の
  /// 要求を捨てる（残すと、後で列が現れた瞬間に焦点を奪う）。行の組が初めてできたとき、本体に PR の diff が無く、何も
  /// 選んでいなければ、「概要」の行を選ぶ。
  func rebuild() {
    let reset = resetIfPullRequestChanged()
    let content = state?.content
    let key = layoutKey(content)
    guard key != builtFrom else { return }
    builtFrom = key
    let previous = layout
    if content == nil {
      if !previous.items.isEmpty { onFocusWillClose() }
      focusRequest = false
    }
    layout = content.map { buildLayout($0, key) } ?? .empty
    commitLayout = content.map(PrCommitLayout.init) ?? .empty
    builtVersion += 1
    if previous.items.isEmpty || reset, !layout.items.isEmpty, selection == nil, diffPath == nil {
      selection = .overview
    }
    guard let selection, layout.index[selection] == nil else { return }
    self.selection = layout.reselect(selection, from: previous) { [self] row in
      if case .folder(_, _, _, let isOpen, _) = layout.items[row] { !isOpen } else { false }
    }
  }

  private func layoutKey(_ content: GitHubPullRequestContent?) -> LayoutKey {
    LayoutKey(
      content: content, asTree: asTree,
      closedFolders: filter.isActive ? filterClosedFolders : closedFolders, filter: filter,
      keep: filter.isActive ? diffPath : nil,
      viewedVersion: filter.unviewedOnly ? state?.viewedVersion : nil,
      commentCounts: filter.commentedOnly ? state?.placements.commentCounts : nil)
  }

  private func buildLayout(_ content: GitHubPullRequestContent, _ key: LayoutKey) -> PrLayout {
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

  /// worktree の今の PR の状態が替わっていれば、見せ方（切り替え・絞り込み・開閉・選択・概要の開閉）を既定に戻す（戻せば true）。
  private func resetIfPullRequestChanged() -> Bool {
    let current = state.map(ObjectIdentifier.init)
    guard current != shownState else { return false }
    let hadState = shownState != nil
    shownState = current
    guard hadState else { return false }
    tab = .files
    filter = PrFilter()
    closedFolders = []
    filterClosedFolders = []
    selection = nil
    isDescriptionOpen = false
    isChecksOpen = false
    pullRequestDescription = PrDescription()
    return true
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

  /// コミットの列が読み直す版。
  var commitsVersion: Int { builtVersion }

  // MARK: - 切り替え・絞り込み

  /// 左の列の切り替えを `tab` にする。変更ファイルの列に焦点があれば、コミットへ切り替える前に本文へ移し、まだ列に届いて
  /// いない焦点の要求を捨てる。
  func show(_ tab: Tab) {
    guard tab != self.tab else { return }
    if tab == .commits {
      onFocusWillClose()
      focusRequest = false
      navigation.drop()
    }
    self.tab = tab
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

  /// ツリーかリストかを切り替える（アプリ全体の選択へ書く）。
  func toggleViewAsTree() {
    onViewAsTree(!asTree)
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

  /// 列の状態。コミットを出している間は無い。変更ファイルの行があればある。無ければ、worktree の今の PR の答えを読んで
  /// いる・PR があってその中身を読んでいる間はこれから来る、それ以外（PR が無い・表示できない・中身が無く読んでもいない）は
  /// 無い。
  var listState: EditorListState {
    if tab == .commits { return .none }
    if !layout.items.isEmpty { return .rows }
    if case .reading = pullRequest.answer { return .coming }
    return state?.isReading == true ? .coming : .none
  }

  /// 列の状態を観測し、`reported` から変わったら知らせる。状態を決める値（切り替え・行の組・worktree の今の PR の答え・PR の
  /// 中身を読んでいるか）はどれも観測するので、どの道で変わってもここが知らせる——答えが「読んでいる」から「PR が無い」
  /// 「表示できない」へ変わっても、PR の状態は替わらないので、worktree の今の PR の知らせは出ない。
  private func observeListState(_ reported: EditorListState) {
    withObservationTracking {
      _ = listState
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        guard let self else { return }
        let state = self.listState
        if state != reported { self.onListStateChange() }
        self.observeListState(state)
      }
    }
  }

  func requestFocus() { focusRequest = true }

  func focusRequestDidApply() { focusRequest = false }

  /// 列へ焦点を入れる要求が残っていれば取り消す。
  func cancelFocusRequest() { focusRequest = false }

  func focusDidChange(_ focused: Bool) {
    if !focused { navigation.drop() }
    isListFocused = focused
  }

  /// パネルが隠れた。待っている開きと焦点の要求を捨てる。
  func panelDidHide() {
    navigation.drop()
    isListFocused = false
    isFilterFocused = false
    focusRequest = false
  }

  // MARK: - コメント

  /// ファイル `path` の、今の diff に置けるスレッドのコメントの総数（PR ごとの状態の置き方から導いた値を読む。見えている行を
  /// 描くたびにスレッドを数えない）。
  func commentCount(of path: String) -> Int {
    state?.placements.commentCounts[path] ?? 0
  }

  // MARK: - 確認済み

  /// ファイル `path` の確認済みを切り替える。
  func toggleViewed(_ path: String) {
    guard let state else { return }
    state.setViewed(!state.isViewed(path), paths: [path])
  }

  /// フォルダの配下 `files` をまとめて切り替える——全部が確認済みなら全部外し、そうでなければ全部付ける。
  func toggleViewed(folder files: [String]) {
    guard let state else { return }
    let all = files.allSatisfy(state.isViewed)
    state.setViewed(!all, paths: files)
  }

  /// 配下 `files` の確認済みの数。
  func viewedCount(of files: [String]) -> Int {
    guard let state else { return 0 }
    return files.count(where: state.isViewed)
  }

  // MARK: - 道具

  /// 再読込——読みの失敗の閉じた印を外し、今のブランチの PR を引き直し、PR があればその中身も読み直す。
  func refresh() {
    pullRequest.clearReadingFailureDismissal()
    pullRequest.reload()
    state?.reload()
  }

  /// PR の GitHub のページをブラウザで開く。
  func openOnGitHub() {
    guard let url = state?.content.flatMap({ URL(string: $0.url) }) else { return }
    onOpenURL(url)
  }

  /// PR の作成ページをブラウザで開く（ブランチが GitHub に無いと確かめられた間は押せない）。
  func createPullRequest() {
    guard case .noPullRequest(let creation) = pullRequest.answer, creation.published != .no,
      let url = creation.url
    else { return }
    onOpenURL(url)
  }
}

/// worktree の今の PR が替わった・その PR の状態が変わったら、行の組を組み直す（元が同じなら組み直さない）。
extension PrPanel: BranchPullRequestObserver {
  func branchPullRequestDidChange(_ pullRequest: BranchPullRequest) {
    rebuild()
    onPullRequestChange()
  }
}
