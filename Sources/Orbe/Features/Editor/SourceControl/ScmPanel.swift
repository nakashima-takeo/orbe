import AppKit

/// ソース管理パネルの面ごとの状態——根のサービスの観測（status・git の状態）・件数・区分の中身と変更の列の行の組・グラフ・
/// 未 push のコミット・HEAD が push 済みか・ステージ済みの行数・選んでいるタブ・絞り込みの文字列・選択・変更の列と絞り込みの欄の焦点。worktree の
/// 事実（メッセージ・操作・失敗）は `SourceControl` が持ち、ここは見せ方と観測だけ。タブと絞り込みは永続せず、根が替われば
/// 面がパネルごと作り直す（タブは「変更」に戻る）。
///
/// 面が見えている間（`isLive`）は根のサービスを握って status を受け、件数（上のバーの Changes の添え字）を出す。行の組み立て・グラフ・
/// 未 push のコミット・HEAD の push 済み・ステージ済みの行数の読み（→ `ScmPanel+Reads`）は、Changes の画面を出している間（`isShown`。
/// 左の列を閉じていても、タブに依らず）だけ行う——件数のために行を組ませず、ほかの画面のために git を起こさない。区分の中身と変更の列の
/// 行の組の組み立ては裏で 1 本ずつ済ませ、main は結果を差し替えて列に行の版を渡すだけ。区分の中身は status が変わったときだけ
/// 作り直し、絞り込みの打鍵では行の組だけを組み直す。グラフの列のコミットは共有のコミット一覧（`commitTree`）へ渡す。
@MainActor @Observable
final class ScmPanel {
  /// グラフを読む件数の刻み。
  static let graphPage = 50
  /// 未 push のコミットを読む件数。
  static let unpushedPage = 50

  /// 根（正準形）。
  let root: String
  /// worktree の状態（メッセージ・操作・失敗）。
  let control: SourceControl
  /// グラフタブの共有コミットツリーモデル。
  let commitTree: CommitTreeModel
  /// 件数（変更のあるファイルの数。git 管理外・未取得は 0）。
  private(set) var count = 0
  /// git 管理下か（nil = まだ分からない）。
  private(set) var isManaged: Bool?
  /// 今の行と件数を作った status のブランチ。
  private(set) var branch: GitStatus.Branch?
  private(set) var changes = ScmChanges.empty
  private(set) var layout = ScmLayout.empty
  /// 変更の列の行の組が変わるたびに進む（列はこれを見て読み直す）。
  private(set) var rowsVersion = 0
  /// グラフとその読み込み中状態。変えるのは `ScmPanel+Reads` の読みだけ。
  var graph: GitCommitGraph?
  var isReadingGraph = false
  /// 未 push のコミット（グラフの窓に依らず読む。読めるまでは nil）。変えるのは `ScmPanel+Reads` の読みだけ。
  var unpushed: GitUnpushedCommits?
  /// 「未 push のコミット」の行の位置（右クリックの当たり）と、メニューを開いている行のコミット。
  @ObservationIgnored var unpushedRows = SidebarRows(rowHeight: Theme.Layout.editorScmUnpushedRow)
  var unpushedMenuTarget: String?
  /// remote の名前と URL（読めるまでは空）。変えるのは `ScmPanel+Reads` の読みだけ。
  @ObservationIgnored var remotes: [String: String] = [:]
  /// ステージ済みの行数と、それを読んだ時点のステージ済みの中身の鍵（`ScmChanges.stagedKey`）。ステージ済みが空なら nil。
  /// 変えるのは `ScmPanel+Reads` の読みだけ。
  var stagedLines: (key: Int, counts: GitLineCounts)?
  /// 左の列のタブ（変更かグラフ。pane が `applyTab(_:)` で写す）。
  private(set) var tab = Tab.changes
  /// 変更の列の絞り込みの文字列。
  private(set) var filter = ""
  private(set) var selection: ScmRowID?
  /// 選んだ行を見える所へ送る要求の版（選択を合わせることと、選んだ行へ送ることを分ける。送るのは版が進んだときだけ）。
  private(set) var revealVersion = 0
  /// 変更の列に焦点がある。
  private(set) var isChangesListFocused = false
  /// 絞り込みの欄に焦点がある（欄が写す）。
  var isFilterFocused = false
  /// 変更の列へ焦点を入れる要求。当てた後に残すと、列が次に現れたときに古い要求が焦点を奪う。当てずに隠れた要求も捨てる。
  private(set) var wantsChangesListFocus = false
  /// アクティブなタブの列（変更の列またはグラフのコミット列）に焦点がある。
  var isListFocused: Bool { tab == .graph ? commitTree.isFocused : isChangesListFocused }
  /// アクティブなタブの列へ焦点を入れる要求がある。
  var wantsListFocus: Bool { tab == .graph ? commitTree.wantsFocus : wantsChangesListFocus }
  /// コミットのメッセージ欄に見えている変換中の字（変換中でなければ空）。欄の見せ方なので、worktree のメッセージには確定する
  /// まで入れない。
  var composition = ""
  /// HEAD が push 済みか（nil = 分からない——remote 追跡 ref が動きうるきっかけの後で読み直している・読めない・今の HEAD と
  /// 違うコミットを読んだ）。push 済みは HEAD のコミットと remote 追跡 ref だけで決まるので、それ以外（HEAD・ローカルの
  /// ブランチ・index の変化、ステージ等の終わり）の読み直しの間は、同じ HEAD なら前の値を使う。HEAD が動けば、コミットの
  /// 違いで分からないになる。
  var isHeadPushed: Bool? {
    guard !headPushIsStale, let headPush, headPush.commit == branch?.commit else { return nil }
    return headPush.isPushed
  }

  /// 行を開く（区分の見出しはその区分の一覧、ファイルの行はそのファイルの個別）。
  @ObservationIgnored var onOpenRow: (ScmRowID, Opening) -> Void = { _, _ in }
  /// 件数と、行を組んでいれば区分の中身と変更の列の行の組を差し替えた。`previous` は区分の中身を今の status から作り直したときの
  /// 前の区分の中身（作り直していなければ nil）、`emptied` は件数が 1 以上から 0 になったか。
  @ObservationIgnored var onChangesDidApply: (_ previous: ScmChanges?, _ emptied: Bool) -> Void =
    { _, _ in }
  /// 破棄の確認を出す（確認が要らなければそのまま破棄する）。
  @ObservationIgnored var onDiscard: ([ScmChanges.File]) -> Void = { _ in }
  /// 変更の列の行の右クリックのメニュー（nil なら出さない）。
  @ObservationIgnored var menu: (ScmRowID) -> NSMenu? = { _ in nil }
  /// 欄の変換を確定する（載っている欄が登録する。欄が無い・変換中でなければ何もしない）。確定した字は、返る前に worktree
  /// のメッセージに入る。
  @ObservationIgnored var confirmComposition: () -> Void = {}
  /// UI からタブの切替が要求された（pane がセッションへ反映する）。
  @ObservationIgnored var onSelectTab: (Tab) -> Void = { _ in }
  /// グラフを 1 回読み終えた直後に呼ばれる（読めて変わっていれば `commitTree` へ反映し、`isReadingGraph` を更新した後）。
  @ObservationIgnored var onGraphDidRead: () -> Void = {}
  /// 読んだ HEAD のコミットが前と替わった直後に呼ばれる。
  @ObservationIgnored var onHeadDidMove: () -> Void = {}
  /// 変更タブ下部の「未 push のコミット」行が押された（グラフタブへ移って該当コミットを開く）。
  @ObservationIgnored var onSelectUnpushedCommit: (String) -> Void = { _ in }
  /// 列の状態（`listState`）が変わった（変わった後の main の回で知らせる）。
  @ObservationIgnored var onListStateChange: () -> Void = {}
  /// 面の workspace の実効設定で、裏の fetch がオンか（使う時点で読む）。
  @ObservationIgnored var autoFetchEnabled: () -> Bool = { true }
  /// キーで行へ動いたときの開きの間引き。
  @ObservationIgnored let navigation = RowNavigationThrottle()
  /// 握っている根のサービス（面が見えている間だけ）。
  @ObservationIgnored private(set) var liveFiles: RootFiles?
  /// 欲しいと届けている裏の fetch の係。
  @ObservationIgnored private(set) var autoFetch: ScmAutoFetch?
  private var buildJob = Job()
  @ObservationIgnored var ownWrites = ScmOwnWrites()
  /// 手元の区分の中身が今の status から作ったものでない（status が届いてから、区分の中身を作る組み立てがまだ始まっていない）。
  private var changesAreStale = true
  /// 走っている組み立てが、区分の中身を作り直している。
  private var buildsChanges = false
  @ObservationIgnored var graphLimit = ScmPanel.graphPage
  @ObservationIgnored var graphJob = Job()
  @ObservationIgnored var unpushedLimit = ScmPanel.unpushedPage
  @ObservationIgnored var unpushedJob = Job()
  @ObservationIgnored var headJob = Job()
  @ObservationIgnored var remotesJob = Job()
  @ObservationIgnored var isReadingStagedLines = false
  var headPush: (commit: String, isPushed: Bool)?
  /// remote 追跡 ref が動きうるきっかけの後、その後に始めた読みが終わるまで（前の値を有効なまま残すと、自分の push の
  /// 直後に amend・取り消しが押せる）。
  var headPushIsStale = false

  /// 読み・組み立て 1 本の直列化。実行中に来た要求は「終わったらもう 1 回」に畳む。
  struct Job {
    var isRunning = false
    var again = false
  }

  /// 面が見えている間 true。立てると根のサービスを握って status を受け、下ろすと離す（行と件数は保つ）。裏の fetch を
  /// 欲しがるのも、この間だけ。
  @ObservationIgnored var isLive = false {
    didSet {
      guard isLive != oldValue else { return }
      if isLive {
        let files = RootFiles.shared(for: root)
        liveFiles = files
        files.addObserver(self)
        resolveManaged()
        statusDidChange()
        if isShown { readGraphAndHead(remoteRefsMayHaveMoved: true) }
      } else {
        liveFiles?.removeObserver(self)
        liveFiles = nil
        decideAutoFetch()
      }
    }
  }

  /// 左の列のタブ。
  enum Tab {
    case changes
    case graph
  }

  /// Changes の画面を出している間 true。出したら行を組み、グラフと未 push のコミットと HEAD の push 済みを読む。
  @ObservationIgnored var isShown = false {
    didSet {
      guard isShown != oldValue else { return }
      if isShown {
        requestBuild()
        readGraphAndHead(remoteRefsMayHaveMoved: true)
      } else {
        panelDidHide()
      }
    }
  }

  init(root: String, commitDetails: CommitDetailStore? = nil) {
    self.root = root
    control = SourceControl.shared(for: root)
    commitTree = CommitTreeModel(details: commitDetails ?? CommitDetailStore(root: root))
    control.addObserver(self)
    navigation.open = { [weak self] in self?.openSelection(.browse) }
    observeListState(listState)
  }

  /// 未 push のコミット（新しい側から高々 `unpushedLimit` 件）。
  var unpushedCommits: [GitUnpushedCommit] {
    unpushed?.commits ?? []
  }

  /// 未 push のコミットが `unpushedLimit` 件より多い（「N+」表記に使う）。
  var unpushedCountHasMore: Bool {
    unpushed?.hasMore ?? false
  }

  /// コミット `oid` が未 push か（読んだ未 push のコミットに無ければ、グラフのその行から導く）。
  func isCommitUnpushed(_ oid: String) -> Bool {
    if unpushed?.commits.contains(where: { $0.oid == oid }) == true { return true }
    return graph?.commits.first { $0.oid == oid }.map { !$0.isPushed } ?? false
  }

  /// 読んだ未 push のコミット `oid` の概要（無ければ nil）。グラフの窓の外の未 push のコミットを本体に出すときに使う。
  func unpushedCommitSummary(of oid: String) -> CommitSummary? {
    guard let commit = unpushed?.commits.first(where: { $0.oid == oid }) else { return nil }
    return CommitSummary(
      oid: commit.oid, subject: commit.subject, author: commit.author,
      authoredAt: commit.authoredAt, isMerge: commit.isMerge, isUnpushed: true)
  }

  /// コミット `oid` が HEAD か upstream から届くか（グラフの窓の外へ押し出されただけか、履歴から消えたか）を問う。根の
  /// サービスを握っていなければ、分からない（nil）と答える。
  func checkCommitInGraphScope(_ oid: String, completion: @escaping (Bool?) -> Void) {
    guard let repo = liveFiles?.repo else { return completion(nil) }
    repo.isCommitInGraphScope(oid, completion: completion)
  }

  // MARK: - 観測

  /// 根のサービスが git 管理下かを読む。握った時点で判定が済んでいればそこで、まだなら判定が済んだ知らせで決まる（判定は
  /// 根のサービスごとに 1 度だけ決まる）。管理下なら裏の fetch を欲しがるか決め直す。
  func resolveManaged() {
    guard let files = liveFiles else { return }
    if files.repo != nil {
      isManaged = true
      decideAutoFetch()
    } else if files.isResolved {
      isManaged = false
    }
  }

  /// 裏の fetch を欲しがるか決め直し、そのリポジトリの係へ届ける。欲しがるのは、面が見えていて（ソース管理パネルを出して
  /// いるかに依らない）、根の git dir が分かり、面の workspace の設定がオンの間。
  func decideAutoFetch() {
    let next = liveFiles?.repo.map(ScmAutoFetch.shared(for:))
    if let autoFetch, autoFetch !== next { autoFetch.setWanted(false, by: self) }
    autoFetch = next
    next?.setWanted(autoFetchEnabled(), by: self)
  }

  /// 区分の中身が、今の status にまだ追いついていない（status を受け取る前・区分の中身を作る組み立てを始める前と最中）。絞り込みの
  /// 打鍵で行の組だけを組み直している間は、追いついたまま。
  var changesArePending: Bool {
    changesAreStale || (buildJob.isRunning && buildsChanges) || liveFiles?.status == nil
  }

  /// status が届いた（か、握り直した根のサービスの status を読む）。
  func statusDidChange() {
    guard liveFiles?.status != nil else { return }
    ownWrites.statusDidArrive()
    changesAreStale = true
    requestBuild()
  }

  /// 件数と、パネルを出していれば区分の中身と変更の列の行の組を、今の入力（status・絞り込みの文字列）から裏で作り直す。組み立ては
  /// 1 本ずつで、走っている間の要求は「終わったらもう 1 回」に畳む——どの組み立ても始めた時点の最新の入力から作るので、届いた
  /// 結果は捨てずに当てられ、最後に当たるのはいつも最新の入力から作った組になる。区分の中身は status が変わったときだけ作り直し、
  /// 絞り込みだけが変わったら手元の区分の中身を使う（直列なので、手元の区分の中身は前の組み立てが当てた最新のもの）。
  private func requestBuild() {
    if buildJob.isRunning {
      buildJob.again = true
      return
    }
    build()
  }

  private func build() {
    guard let status = liveFiles?.status else { return }
    buildJob.isRunning = true
    let rows = isShown
    let built = rows && !changesAreStale ? changes : nil
    let builtFrom = built == nil ? ownWrites.statusNumber : ownWrites.rowsNumber
    buildsChanges = rows && built == nil
    if rows { changesAreStale = false }
    let branch = status.branch
    let filter = self.filter
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard rows else {
        let count = ScmChanges.count(status)
        return Self.deliver {
          self?.apply(branch: branch, count: count, changes: nil, layout: nil, builtFrom: builtFrom)
        }
      }
      let changes = built ?? ScmChanges.build(status)
      let layout = ScmLayout.build(changes, filter: filter)
      Self.deliver {
        self?.apply(
          branch: branch, count: changes.count, changes: built == nil ? changes : nil,
          layout: layout, builtFrom: builtFrom)
      }
    }
  }

  /// 裏の結果を main へ返す。
  private nonisolated static func deliver(_ body: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async { MainActor.assumeIsolated(body) }
  }

  /// 裏の結果を差し替え、待っている組み立てがあれば始める。区分の中身を作り直したときは、選んでいたファイルの行が区分の中身から
  /// 無くなっていれば選択を外す（ほかの行へは移さない。絞り込みで隠れているだけの行は、選択を保つ）。置き換えた区分の中身と行の組は
  /// 裏で手放す（数万行の解放を main に載せない。列が握る写しは列が裏で手放す）。行を組んだ（パネルを出している）なら、
  /// ステージ済みの中身が変わっていれば行数を読み直す。
  private func apply(
    branch: GitStatus.Branch?, count: Int, changes: ScmChanges?, layout: ScmLayout?,
    builtFrom: Int
  ) {
    buildJob.isRunning = false
    buildsChanges = false
    let emptied = self.count > 0 && count == 0
    self.branch = branch
    self.count = count
    var previous: ScmChanges?
    var replaced: (changes: ScmChanges, layout: ScmLayout)?
    if let layout {
      replaced = (changes: self.changes, layout: self.layout)
      if let changes {
        previous = self.changes
        self.changes = changes
        if case .file(let section, let path)? = selection,
          changes.file(in: section, path: path) == nil
        {
          self.selection = nil
        }
        ownWrites.rowsDidApply(builtFrom: builtFrom)
      }
      self.layout = layout
      rowsVersion &+= 1
      stagedDidChange()
    }
    onChangesDidApply(previous, emptied)
    previous = nil
    if buildJob.again {
      buildJob.again = false
      build()
    }
    if let old = replaced {
      replaced = nil
      DispatchQueue.global(qos: .utility).async { withExtendedLifetime(old) {} }
    }
  }

  // MARK: - タブ・絞り込み・選択

  /// pane からタブの反映を受ける（切替直前の状態クリアは `willChangeTab()` が先に済ませる）。
  func applyTab(_ next: Tab) {
    guard next != tab else { return }
    tab = next
  }

  /// タブ切替直前に、両タブの間引き・焦点状態・焦点要求を一括クリアする（パネルが隠れたときと同じ）。
  func willChangeTab() {
    panelDidHide()
  }

  /// 絞り込みの文字列を `text` にする（区分の中身は作り直さず、行の組だけを組み直す）。
  func setFilter(_ text: String) {
    guard text != filter else { return }
    filter = text
    if isShown { requestBuild() }
  }

  /// 行を選ぶ（nil で外す）。選択は行の同一性（区分・パス）で持ち、status の変化で行がずれても同じ行を指す。`reveals` なら、
  /// 列はその行を見える所まで送る（区分を移ったファイルを追うときは送らない——列を送ると、続けて押す錨が外れる）。
  func select(_ id: ScmRowID?, reveals: Bool = true) {
    selection = id
    if reveals, id != nil { revealVersion &+= 1 }
  }

  // MARK: - 焦点

  func requestListFocus() {
    if tab == .graph {
      commitTree.requestFocus()
    } else {
      wantsChangesListFocus = true
    }
  }

  func listFocusRequestDidApply() {
    wantsChangesListFocus = false
  }

  /// 列へ焦点を入れる要求が残っていれば取り消す。
  func cancelListFocusRequest() {
    if wantsChangesListFocus { wantsChangesListFocus = false }
    commitTree.cancelFocusRequest()
  }

  /// 変更の列の焦点が入った・抜けた。抜けたら待っている開きを捨てる。
  func listFocusDidChange(_ focused: Bool) {
    if !focused { navigation.drop() }
    isChangesListFocused = focused
  }

  /// パネルが隠れた（隠れた view は焦点が抜けたことを知らせない）。両タブの間引き・焦点状態・焦点要求を落とす。
  func panelDidHide() {
    navigation.drop()
    if isChangesListFocused { isChangesListFocused = false }
    if isFilterFocused { isFilterFocused = false }
    if wantsChangesListFocus { wantsChangesListFocus = false }
    commitTree.panelDidHide()
  }
}
