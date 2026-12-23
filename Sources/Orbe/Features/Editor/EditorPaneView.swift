import AppKit
import OrbeEditorCore
import SwiftUI

/// エディター面の AppKit 側の根。骨の幾何——上のバー、その下に左の列（開いているとき）｜本体——を `layout()` が解き、
/// SwiftUI の root（上のバー・左の列・本体が空のときの器・一覧の器）と本体（セッションが画面から導いた中身——文書の並びか
/// 差分の面の並び）を frame で置く。上のバーとその地のほかは 1 枚の view（`belowBar`）にまとめ、⌥ の
/// 透かしの濃さはそこへ掛かる。地は chrome と同じ veil を、バーの分とバーより下の分に分けて塗る。
///
/// 本体で編集する文書（文書の本体ならその文書、差分の本体ならキーの行き先の区画の新しい側の文書）の「変わった」（viewport・選択・本文）は
/// pane が 1 つずつ受け、検索・出現の強調・diff・プロジェクト検索へ配る——文書側の closure は単一のまま、扇出はここが持つ。
/// 一致の地は、ファイル内検索とプロジェクト検索の 2 つの出どころの和を pane が面へ押す（`pushFindGround`）。
/// 俯瞰（ミニマップ・スクロールバーと印・影）は面が、押された強調の地から自分で描く。
///
/// 骨の状態は写し（`EditorShellModel`）と、観測できる持ち主（ツリー・各パネルの状態・一覧の器・左の列の開閉）に持ち、
/// SwiftUI は `EditorSession` / `EditorDocument` を直接観測しない。
/// セッションの変化は `sessionDidChange` 1 本で受け、左の列の中身 → 面の差し替え → ツリーの追従の順に進める。
/// ツリー・プロジェクト検索・ソース管理パネルは面が画面に見えている間（窓に付き、隠れていない）だけ根のサービスを握る。
///
/// chrome キーは `performKeyEquivalent` で先取りし、window コマンドは連経由で上位へ、⌘S は保存、
/// 各面共通のキーのうち ⌘F はファイル内検索、文字サイズの ⌘+ / ⌘- / ⌘0 は消費だけし、残り（⌘↑↓）と通常の打鍵は
/// テキスト面へ流す。
/// 空状態では通常の打鍵を飲む——エディター焦点中に端末へ届けない。
final class EditorPaneView: NSView {
  weak var group: TabGroup?
  /// worktree の今の PR が替わった・その PR の状態が変わった（連が上段の現在地を描き直させる）。
  var onPullRequestChange: () -> Void = {}
  /// 骨の写し（pane が書き SwiftUI が読む値と、骨の操作の閉包）。
  let shell = EditorShellModel()
  /// エクスプローラーのツリー。根が変われば作り直す。
  private(set) var tree: FileTree
  let barHost: EditorBarHost
  /// 上のバーより下の中身をまとめる view（面いっぱいの枠で、中身はバーの下に置く）。
  let belowBar = EditorBelowBar()
  /// 地の veil——上のバーの分と、バーより下の分（`belowBar` の中。透かしの間はバーより下と一緒に見えなくなる）。
  let barGround = NSView()
  let belowGround = NSView()
  /// 器が透かしている（上のバーの ⌥ 案内を押している間の姿にする）。
  var isPeeking = false {
    didSet {
      shell.isPeeking = isPeeking
      confirmHost.alphaValue = isPeeking ? 0 : 1
      if isPeeking { clearHoveredLink() }
    }
  }
  /// エディター面（Z=1）の直下に重なるタブ面の種別（端末／ハーネス）。
  var underlayKind = EditorUnderlayKind.terminal {
    didSet { syncUnderlayKind(from: oldValue) }
  }
  let sideHost: EditorMenuHost<EditorSideRoot>
  let faceHost: NSHostingView<EditorFaceRoot>
  /// PR の案内（本体が案内の間だけ見せ、隠すだけで壊さない）。
  let pullRequestNoticeHost: NSHostingView<PrNoticeRoot>
  /// 本体（セッションが画面から導いた中身）。
  var body = EditorBody.empty
  /// PR の概要の一覧へ最後に同期させた一覧・PR の状態とファイル列・確認済みの版（一致すれば再同期を O(1) で省く）。
  var trackedPullRequestOverview: PullRequestOverviewSync?
  /// PR コミットの自動再読込を最後に走らせた `bounds == .ready` の組（同一 PR・同一両端での重複再読込を防ぐ）。
  var lastReadyBounds: PullRequestReadyBounds?
  /// 変更タブの一覧が裏にある間に区分の中身が変わり、次に本体へ載せるときに同期が要る一覧。
  weak var changesListPendingSync: EditorDiffList?
  /// 行内入力が焦点を失った後の判定を待っている、その入力の世代（待っていなければ nil）。
  var inlineInputFocusCheck: Int?
  /// ツリーで最後に選択表示した Files の今の文書（替わったときだけツリーを追従させる）。
  private weak var revealedDocument: EditorDocument?
  /// 見ている（本体に出ていて、面が見えている）差分の並び。
  var watchedDiffList: EditorDiffList?
  /// 開いた diff や一覧の行が左の列の一覧にまだ無い間の、その行き先（行ができたら選択表示する。`expands` ならコミットの行を
  /// 展開してから）。
  enum AwaitingRow {
    case diff(EditorDiff.Key)
    case list(DiffListID, expands: Bool)
  }
  var diffAwaitingRow: AwaitingRow?
  /// 焦点を預かっている一覧の画面（Changes・PR。行が出たら一覧へ渡す。→ `holdListFocus`）。
  var heldListFocus: EditorScreen?
  /// ツリーの × を押した後の押し続けの守り（→ `closeFromTree`）。
  var treeMarkPressGuard: RowListPressGuard?
  /// 並列の diff の左右の面の分け方（Changes と PR の差分の並びが共有する。保存しない）。
  var diffSplit = DiffSideSplit.even
  /// 差分の変更行選択バナーの状態と host。
  let selectionBanner = DiffSelectionBannerState()
  private(set) lazy var selectionBannerHost = DiffSelectionBannerHost(
    rootView: selectionBannerRoot())
  /// 知らせを結んでいる文書（本体で編集する文書を結んだもの——`bindEditedDocument`）。
  weak var boundDocument: EditorDocument?
  /// ファイル内検索の状態と、上のバーの欄の持ち主（pane ごと）。欄の状態は出している間だけある。
  let search = EditorSearch()
  let findField = EditorFindField()
  /// 出現の強調の状態（pane ごと）。
  let occurrences = EditorOccurrences()
  /// プロジェクト検索の状態（pane ごと＝連ごと）。
  let projectSearch: ProjectSearch
  /// 検索結果の列。検索パネルが隠れている間も持ち、出し直すたびに作り直さない。
  let searchResults: RowList<SearchResultsSource>
  /// プロジェクト検索が一致を開いて本文に置いた選択。その文書の選択が動けば忘れる（→ `projectSearchSeed`）。
  var searchPlacedSelection: SearchPlacedSelection?
  /// コミット詳細の共有キャッシュ。面ごとに 1 つ持ち、根が変われば作り直す（同じ面内の Changes グラフと PR コミットで共有する）。
  private(set) var commitDetails: CommitDetailStore
  /// 本体に出ているコミットが一覧から外れたときの、履歴（PR はその範囲）から消えたかの確認（Changes のグラフ・PR のコミット）。
  var graphCommitRemoval = CommitRemovalCheck<GraphCommitRemovalKey>()
  var pullRequestCommitRemoval = CommitRemovalCheck<PullRequestCommitRemovalKey>()
  /// ソース管理パネルの状態と、コミットのポップアップの持ち主（面ごと。根が変われば組で作り直す）。
  private(set) var scm: ScmPanel
  private(set) var commitPopup: ScmCommitPopup
  /// ソース管理の変更の列とグラフの列（検索結果の列と同じく、パネルが隠れている間も持つ）。
  private(set) var scmList: RowList<ScmListSource>
  private(set) var scmGraphList: RowList<CommitListSource>
  /// PR のパネルの状態と、変更ファイルの列とコミットの列（面ごと。根が変われば作り直す）。
  private(set) var pullRequest: PrPanel
  private(set) var pullRequestList: RowList<PrListSource>
  private(set) var pullRequestCommitList: RowList<CommitListSource>
  /// レビューのポップアップの持ち主（面ごと。根が変われば作り直す）。
  private(set) var reviewPopup: PrReviewPopup
  /// 一覧の器（今の項目のボタンに付いて浮く一覧）と、その地と下の案内の host。器の行の列と host は、開いている間だけ
  /// バーより下の最前面に出す。
  let itemList = EditorItemList()
  let itemListHost: EditorItemListHost
  /// Files の一覧を器に載せる側。
  private(set) lazy var openFilesList = OpenFilesList(pane: self)
  /// Changes・PR の変更ファイルの一覧を器に載せる側。
  private(set) lazy var changedFilesList = ChangedFilesList(pane: self)
  /// エクスプローラーの行の並びの位置（右クリックの当たり）と、メニューの対象に枠を付ける橋渡し。
  var explorerLayout = ExplorerLayout()
  private(set) lazy var explorerMenuMark = MenuTargetMark<String> { [weak self] in
    self?.tree.menuTarget = $0
  }
  /// 「未 push のコミット」の、メニューの対象の行に枠を付ける橋渡し。
  private(set) lazy var unpushedMenuMark = MenuTargetMark<String> { [weak self] in
    self?.scm.unpushedMenuTarget = $0
  }
  /// 上のバーの今の項目のボタンの枠（バーの座標＝面の座標。ボタンが出ていなければ nil）。一覧の矩形の入力。
  var itemButtonFrame: CGRect?
  /// 上のバーの札（ブランチ名・PR）の枠（出している画面ごと。バーの座標＝面の座標。札が出ていなければ無い）。
  var barChipFrames: [EditorScreen: CGRect] = [:]
  /// 右クリックのメニューから外のページを開く（既定は OS の既定のブラウザ）。
  var onOpenURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
  /// ポップアップの器（上のバーの右端のボタンから、バーの右下に開く）と、ポップアップとその下に並ぶ札を置く host（バーより
  /// 下の層）。
  let popup: EditorPopup
  private(set) lazy var dockHost = EditorDockHost(rootView: dockRoot())
  /// ポップアップを開く前のフォーカスの場所（閉じたら、きっかけが求めれば戻す）。
  var popupReturn = FocusPlace.body
  /// ポップアップが開いている間の、フォーカスの行き先の見張り。
  var popupFocusWatch: EditorFocusWatch?
  /// 面の中の確認の器と、その host（面の最前面）。確認を出す前のフォーカスの場所と、出ている間のフォーカスの見張り。
  let confirm = EditorConfirm()
  private(set) lazy var confirmHost = EditorConfirmHost(confirm: confirm, root: confirmRoot())
  var confirmReturn = FocusPlace.body
  var confirmFocusWatch: EditorFocusWatch?
  /// 上のバーの右端の主な操作のボタンの枠（ボタンの印ごと。バーの座標＝面の座標。今あるボタンの分だけ）。ポップアップの外の
  /// 押下の判定の入力。
  var actionButtonFrames: [UUID: CGRect] = [:]
  /// イベントの監視（窓に付いている間だけ）。拾うのは循環のキー・F4 / ⇧F4・PR の画面のキー v と c・捨てるキーリピートと、
  /// 結果の列・一覧の器の外の押下。
  var eventMonitor: Any?
  /// 焦点を移したキー（esc で面の器を閉じた・キー c で欄を開いた）を押し続けている間の、そのキーの字
  /// （→ `keyRepeatIsSwallowed`）。
  var swallowedRepeat: String?
  /// 循環の途中——監視が直前に見たキーが、画面を切り替えた循環のキーだった（→ `handleCycleKey`）。
  var isCyclingScreens = false
  /// 左の列の幅と開閉（アプリ全体で 1 つ。`configure` が本物を配る）。変化を観測して置き直す。
  private(set) var sidebar = EditorSidebarState() {
    didSet { observeSidebar() }
  }
  /// Files の画面の左の列の中身（エクスプローラーか検索。保存しない）。
  var filesPanel = EditorShellModel.Panel.files {
    didSet { syncPanel() }
  }
  /// 左の列と本体の境のドラッグの当たり。
  let sidebarHandle = ColumnResizeHandle()
  private(set) var localization = LocalizationStore(language: .systemDefault)
  private(set) var fontResolver = ChromeFontResolver()
  /// 面の workspace の実効設定（使う時点で読む。窓が連を作るときに配る）。
  var settings: () -> EffectiveSettings = { EffectiveSettings(SettingsLayer()) }
  /// 地の veil。設定パレットで不透明度を変えた直後も追従する（観測して再描画）。
  var translucency: ChromeTranslucency? {
    didSet { observeTranslucency() }
  }
  /// 本文ペイン左下のリンクホバープレビュー（遅延マウント。制御は `EditorPaneView+LinkHover.swift`）。
  var linkHover: LinkHoverOverlay?

  init(root: String) {
    tree = FileTree(root: root)
    let projectSearch = ProjectSearch(root: root)
    self.projectSearch = projectSearch
    let searchResults = RowList(
      source: SearchResultsSource(search: projectSearch), rowHeight: Theme.Layout.editorSearchRow)
    self.searchResults = searchResults
    let commitDetails = CommitDetailStore(root: root)
    self.commitDetails = commitDetails
    let scm = ScmPanel(root: root, commitDetails: commitDetails)
    self.scm = scm
    let popup = EditorPopup()
    self.popup = popup
    let commitPopup = ScmCommitPopup(panel: scm, popup: popup)
    self.commitPopup = commitPopup
    let scmList = Self.scmList(scm)
    self.scmList = scmList
    let scmGraphList = Self.commitList(scm.commitTree)
    self.scmGraphList = scmGraphList
    let pullRequest = PrPanel(root: root, source: .gh(), commitDetails: commitDetails)
    self.pullRequest = pullRequest
    pullRequestList = Self.pullRequestList(pullRequest)
    pullRequestCommitList = Self.commitList(pullRequest.commitTree)
    let reviewPopup = PrReviewPopup(pullRequest: pullRequest.pullRequest, popup: popup)
    self.reviewPopup = reviewPopup
    barHost = EditorBarHost(
      rootView: EditorBarRoot(
        shell: shell, sidebar: sidebar, itemList: itemList, scm: scm, commitPopup: commitPopup,
        pullRequest: pullRequest.pullRequest, pullRequestPanel: pullRequest,
        reviewPopup: reviewPopup, findField: findField, localization: localization,
        fontResolver: fontResolver))
    sideHost = EditorMenuHost(
      rootView: EditorSideRoot(
        shell: shell, tree: tree, search: projectSearch, searchResults: searchResults, scm: scm,
        scmList: scmList, scmGraphList: scmGraphList, pullRequest: pullRequest,
        pullRequestList: pullRequestList, pullRequestCommitList: pullRequestCommitList,
        sidebar: sidebar, localization: localization, fontResolver: fontResolver))
    faceHost = NSHostingView(rootView: EditorFaceRoot(localization: localization, scm: scm))
    pullRequestNoticeHost = Self.pullRequestNoticeHost(pullRequest)
    itemListHost = EditorItemListHost(
      rootView: EditorItemListRoot(
        itemList: itemList, localization: localization, fontResolver: fontResolver,
        translucency: ChromeTranslucency()))
    super.init(frame: .zero)
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
    assembleViews()
    wireSidebarHandle()
    wireShell()
    wireSearch()
    wireTree()
    wireListMenus()
    wireProjectSearch()
    wireCommitDetails()
    wireSourceControl()
    wirePullRequest()
    wireItemList()
    wireDock()
    wireConfirm()
    observeSidebar()
    registerForDraggedTypes([.fileURL])
  }
  required init?(coder: NSCoder) { fatalError("not supported") }

  deinit {
    eventMonitor.map(NSEvent.removeMonitor)
  }

  override var isFlipped: Bool { true }

  /// 窓の環境（透過・言語・フォント割り当て・左の列の状態）を面へ配る。別 root は Environment を継承しないので root を
  /// 作り直す。
  func configure(
    translucency: ChromeTranslucency, localization: LocalizationStore,
    fontResolver: ChromeFontResolver, sidebar: EditorSidebarState
  ) {
    self.translucency = translucency
    self.localization = localization
    self.fontResolver = fontResolver
    self.sidebar = sidebar
    teardownLinkHover()
    installRoots()
    needsLayout = true
  }

  private func installRoots() {
    barHost.rootView = EditorBarRoot(
      shell: shell, sidebar: sidebar, itemList: itemList, scm: scm, commitPopup: commitPopup,
      pullRequest: pullRequest.pullRequest, pullRequestPanel: pullRequest,
      reviewPopup: reviewPopup, findField: findField, localization: localization,
      fontResolver: fontResolver)
    sideHost.rootView = EditorSideRoot(
      shell: shell, tree: tree, search: projectSearch, searchResults: searchResults, scm: scm,
      scmList: scmList, scmGraphList: scmGraphList, pullRequest: pullRequest,
      pullRequestList: pullRequestList, pullRequestCommitList: pullRequestCommitList,
      sidebar: sidebar, localization: localization, fontResolver: fontResolver)
    faceHost.rootView = faceRoot()
    pullRequestNoticeHost.rootView = pullRequestNoticeRoot()
    selectionBannerHost.rootView = selectionBannerRoot()
    diffList?.refreshHeaders()
    itemListHost.rootView = EditorItemListRoot(
      itemList: itemList, localization: localization, fontResolver: fontResolver,
      translucency: translucency ?? ChromeTranslucency())
    dockHost.rootView = dockRoot()
    confirmHost.root = confirmRoot()
    itemList.emoji = fontResolver.emojiFont
  }

  // MARK: - セッション → 骨

  /// セッションが変わった。左の列の中身を画面に合わせ、セッションが画面から導いた本体を見せ、Files の今の文書が替わって
  /// いればツリーの祖先を開いてそのファイルを選択する。本体が空のまま画面が替わったときも、器の中身は画面で決まるので
  /// 置き直す。差分の見出し（文書の印）・上のバーの今の項目・開いている一覧の中身も写し直す。
  func sessionDidChange() {
    guard let group else { return }
    syncPanel()
    show(group.editor.body)
    refreshFace()
    diffList?.refreshHeaders()
    let active = group.editor.activeDocument
    if active !== revealedDocument {
      revealedDocument = active
      if let active { tree.reveal(active.url) }
    }
    syncPullRequestDiffPath()
    syncCommitTrees()
    reconcileWithLists()
    refreshCurrentItem()
    refreshOpenMarks()
  }

  /// 根が変わった（cd）。面の中の確認をキャンセルで閉じ、ポップアップを閉じ（戻したフォーカスは、パネルが外れる前に本体へ
  /// 移す決まりを通る）、ツリーとソース管理パネル（とコミットのポップアップの持ち主）と PR のパネル（とレビューのポップアップの
  /// 持ち主）を作り直し（前の根の PR は見るのをやめる）、握っていたなら握り直す（worktree の状態——メッセージ・操作・失敗——は
  /// worktree ごとに残るので、戻れば同じものが見える）。プロジェクト検索は結果を捨て、この面の検索パネルが画面に見えていれば
  /// 今の問いで検索し直す（裏の連の cd で見えない根を探さない）。
  func setRoot(_ root: String) {
    guard root != tree.root else { return }
    confirm.close(.itemGone)
    popup.close(.itemGone)
    tree.cancelInput()
    // エクスプローラーは同じ欄のまま作り直したツリーへ替わり、欄の焦点を新しいツリーへ写さないので、作り直す前に焦点を面の
    // 行き先へ移す。
    if tree.explorerFocus == .filter { reclaimSidebarFocus() }
    tree.isLive = false
    tree = FileTree(root: root)
    wireTree()
    // パネルは作り直されて列が窓から外れるので、外れる前に焦点を面の行き先へ移す。
    if focusIsInSourceControl { reclaimSidebarFocus() }
    changesListPendingSync = nil
    scm.isShown = false
    scm.isLive = false
    commitDetails.isLive = false
    commitDetails.invalidate()
    graphCommitRemoval.clear()
    pullRequestCommitRemoval.clear()
    commitDetails = CommitDetailStore(root: root)
    wireCommitDetails()
    scm = ScmPanel(root: root, commitDetails: commitDetails)
    commitPopup = ScmCommitPopup(panel: scm, popup: popup)
    scmList = Self.scmList(scm)
    scmGraphList = Self.commitList(scm.commitTree)
    wireSourceControl()
    if focusIsInPullRequest || pullRequest.isFilterFocused { reclaimSidebarFocus() }
    lastReadyBounds = nil
    pullRequest.isShown = false
    pullRequest.isTracking = false
    pullRequest = PrPanel(root: root, source: .gh(), commitDetails: commitDetails)
    pullRequestList = Self.pullRequestList(pullRequest)
    pullRequestCommitList = Self.commitList(pullRequest.commitTree)
    reviewPopup = PrReviewPopup(pullRequest: pullRequest.pullRequest, popup: popup)
    wirePullRequest()
    projectSearch.setRoot(root, searchNow: showsSearchPanel && projectSearch.isLive)
    updateLiveness()
    installRoots()
    if let url = group?.editor.activeURL { tree.reveal(url) }
    refreshCurrentItem()
    refreshOpenMarks()
  }
}
