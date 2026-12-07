import SwiftUI

/// worktree パレットの表示状態（@Observable）。左レールのカテゴリと操作しているペインを持ち、一覧のソース
/// （`source`）から見える行を組み、⇥ 起動先切替・⇧⇥ ベース切替・決定の意図をクロージャで外へ配線する（取得は
/// provider、行の組み立ては `WorktreePaletteListBuilder`）。
@Observable final class WorktreePaletteModel {

  /// 一覧のソース。書くのは `setSource(_:)` だけ。
  private(set) var source: WorktreePaletteSource = .loading
  /// 左レールで選んでいるカテゴリ。書くのはカテゴリの操作だけ。
  private(set) var category: WorktreePaletteCategory = .all
  /// 操作しているペイン。切り替えをロックしている間は `activePane` が一覧として読む。
  private(set) var pane: WorktreePalettePane = .list
  /// 最新の分類結果（provider が組み直しのたびに更新）。nil は掃除の分類の取得が未完了。カテゴリに依らず掃除のモデルへ
  /// 渡す（選べるかは行ごとの `isReady` が決める）。
  var classification: [CleanRow]? {
    didSet { clean.apply(rows: classification ?? []) }
  }
  /// 分類の材料がまだ動いているか（provider の導出値。0 行の掃除にスケルトンを出す入力）。
  var classificationPending = false {
    didSet { clean.classificationPending = classificationPending }
  }
  /// 掃除の状態。パレットを開いている間ずっと保つ。
  let clean = WorktreeCleanModel()
  /// 右ペインに重なっている画面。入るたびに作り直し、出るときに捨てる。書くのは `enter(_:)` と `leaveSubscreen()` だけ。
  private(set) var subscreen: WorktreePaletteSubscreen?
  /// 選択とホバー追従ガード（汎用パレットと共有する `ModalSelection`）。
  private var selection = ModalSelection(0) {
    didSet { updateSelectedItemPlan() }
  }
  /// 選択が入力の規則（`defaultSelection`）に従っている。入力・カテゴリ・チップが変わると true になり、ユーザーが選択を
  /// 動かすと false になる——git の事実の到着や有効性の答えで選択を動かしてよいのは、true の間だけ。
  private var selectionFollowsInput = true
  /// パレットを開いた時刻（仮の名前の生成に使う。開いている間は動かさない）。
  let openedAt: Date
  /// クイック作成で作る仮の名前。作成行の規則が変わったときだけ作り直す——下部プレビューに出す名前と、↵ で
  /// 作る名前を同じ値にする。
  private(set) var provisionalName: String?

  init(openedAt: Date = Date()) {
    self.openedAt = openedAt
  }

  /// 右ペインの中身。重なっている画面があればその画面、無ければカテゴリが決める。
  var mode: WorktreePaletteMode {
    switch subscreen {
    case .refresh?: .refresh
    case .basePicker?: .basePicker
    case nil: category == .clean ? .clean : .list
    }
  }

  /// 右ペインに画面を重ねる（重なっていた画面は捨てる）。
  func enter(_ screen: WorktreePaletteSubscreen) {
    subscreen = screen
    focus()
  }

  /// 重なっている画面を捨てて一覧へ戻る。
  func leaveSubscreen() {
    subscreen = nil
    focus()
  }

  /// 可視行の中での位置を表す選択 index。ホバー追従以外の代入はモダリティを `.keyboard` へ戻す（→ `ModalSelection`）。
  var selected: Int {
    get { selection.value }
    set { selection.value = newValue }
  }

  /// 実マウス移動（`MouseMovedDetector`）で `.pointer` に切り替える。
  var inputModality: InputModality {
    get { selection.modality }
    set { selection.modality = newValue }
  }

  /// ホバー開始による選択追従。実マウス移動後（`.pointer`）だけ効き、決定（`onExecute`）は呼ばない。
  /// ガード条件は決定（`activate(at:)`）と同じ——入力ロック中・範囲外では選択を動かさない。
  func hoverSelect(_ index: Int) {
    guard !isLocked, items.indices.contains(index), inputModality == .pointer else { return }
    pane = .list
    selectionFollowsInput = false
    selection.hoverSelect(index)
  }
  /// focus トリガ。`focus()` だけが進め、SwiftUI が監視して `@FocusState` を立てる。
  private(set) var focusToken = 0

  /// ヘッダ ❯ の入力（行を絞る語・新しいブランチ名）。
  var query = "" {
    didSet { refreshVisible() }
  }
  /// 入力の分類。一覧のソースがリポジトリのときだけ値を持つ。
  private(set) var queryKind: WorktreeQueryKind?
  /// ⇥ で巡回する起動先。既定の agent、残りの検出 agent、shell の順。書くのは起動先の操作
  /// （`WorktreePaletteModel+Target.swift`）だけ。
  var targets: [WorktreePaletteTarget] = []
  /// 既定の agent（印を付ける起動先）。既定未確定または agent が無ければ nil。
  var defaultTarget: WorktreePaletteTarget?
  /// ⇥ で巡回する選択起動先の index。初期は先頭。書くのは起動先の操作だけ。
  var selectedTargetIndex = 0
  /// Issue・PR から agent を起動するとき、その番号と URL を最初の入力として渡すか（`⌘I`）。開いている間はすべての
  /// Issue・PR に共通。
  private(set) var passesFirstInput = true
  /// オンの絞り込みチップ（Issues 用と PRs 用。開いている間だけ保つ）。
  private(set) var issueFilters: Set<GitHubItemFilter> = []
  private(set) var pullRequestFilters: Set<GitHubItemFilter> = []
  /// 選んでいる Issue・PR の行で、↵ でどのブランチをどう用意するか（開く・作る・決まらない・扱えない）。PR は一覧の
  /// ソースを組んだ時点の値を読む。Issue は選択か一覧のソースが変わったときに、一覧のソースが持つ決め方の材料
  /// （`WorktreeBranchPlanner`）で 1 回計算する（作成先のディレクトリの確認を含むので、描画のたびに計算しない）。
  private(set) var selectedItemPlan: WorktreeBranchPlan?
  /// 実行失敗の一時表示（palette は閉じない）。
  var errorMessage: String?
  /// 決定の後、行き先が決まるまでの待ち（`prepareDirectory` の実行中）の進捗表示フラグ（palette は閉じない）。
  /// true の間はフッターにスピナ＋「作成中…」を出し、入力（Enter 再実行・選択移動・検索）を受け付けない。
  var isPreparing = false
  /// 行がまだ決まらない間に押された ↵（と、表示するかが決まらない作成行のタップ）の保留（→ `activate()`）。
  /// 書くのはモデル（拡張を含む）だけ。
  var pendingActivation: WorktreePalettePendingActivation?
  var hasPendingActivation: Bool { pendingActivation != nil }

  /// 打った名前がブランチ名として有効かの、最後に届いた git の答え。今の入力への答えかは `name` で見る。
  var branchNameAnswer: (name: String, isValid: Bool)? {
    didSet { refreshVisible() }
  }
  /// ベースを選ぶ画面で選んだ名前（選んだ後だけ列に出る）。
  var pickedBase: String? {
    didSet { reconcileBase() }
  }
  /// 選んだ選択肢の役割。nil は「まだ選んでいない」で、初期規則（前回、無ければ既定）が当たる。
  var selectedBaseRole: WorktreeBaseRole?
  /// ベースの選択肢（事実と選んだ名前から純関数で組んだ値）。
  private(set) var baseChoices: [WorktreeBaseChoice] = WorktreeBaseChoices.build(
    facts: nil, picked: nil)

  var onDismiss: () -> Void = {}
  /// プライマリ実行（↵／行タップ）。行き先を解決して起動する。最初の入力の元は、Issue・PR の行で `⌘I` がオンのとき
  /// だけ渡る（文に組むかは起動先が決める）。呼ぶのは決定の経路（`activate(at:)` と項目の決着）だけ。
  var onExecute: (WorktreeDestination, WorktreePaletteFirstInput.Subject?) -> Void = { _, _ in }
  /// Issue・PR のページをブラウザで開く。
  var onOpenURL: (URL) -> Void = { _ in }
  /// 入力が変わった。その名前がブランチ名として有効かを問う（答えは `applyBranchNameCheck`）。
  var onCheckBranchName: (String) -> Void = { _ in }
  /// 掃除の削除を実行する（⌘↵ と失敗分の再試行が共に通る）。中断用のトークンも一緒に渡す。
  var onCleanExecute: ([CleanDeleteRequest], CleanRunToken) -> Void = { _, _ in }
  /// 掃除の失敗行をタブで開く。パスは解決済み（既存 worktree）なので `prepareDirectory` を通らない。
  var onOpenWorktree: (String) -> Void = { _ in }
  /// 最新化画面の決定。選んだ作り方で用意して起動する（最新化して／そのまま）。
  var onSettleStale: (WorktreePaletteStaleChoice, WorktreeBranchSync) -> Void = { _, _ in }

  /// キー操作を受けるため focusToken を進めて first responder を確定させる。
  func focus() { focusToken &+= 1 }

  /// 可視セクション。一覧のソース・カテゴリ・入力・有効性の答えの変化時に 1 回だけ計算して保持する——1 回の打鍵で
  /// 何度も読まれるので、読むたびに全行を照合し直すと件数が千を超えたとき打鍵がもたつく。
  private(set) var visibleSections: [WorktreePaletteSection] = []

  /// 可視行を平坦化（選択・フッター連動・スクロールの単位）。
  private(set) var items: [WorktreePaletteItem] = []

  /// 可視行の組み立ての結果のうち、行以外のもの。
  private(set) var listSummary = WorktreePaletteListBuilder.Summary()

  /// 左レールの Branches の件数。リポジトリでなければ nil。
  var branchCount: Int? { listSummary.branchCount }

  /// 一覧のソースを差し替える（provider が組み直しのたびに 1 回だけ呼ぶ）。行を組み直し、選択を戻し、預かった ↵ を
  /// 決着させる。
  func setSource(_ new: WorktreePaletteSource) {
    let old = source
    let previous = selectedItem?.action
    source = new
    let rules = new.repository?.rules
    if rules != old.repository?.rules {
      provisionalName = rules.map { WorktreeProvisionalBranchName.make(at: openedAt, rules: $0) }
    }
    if new.repository?.baseFacts != old.repository?.baseFacts { reconcileBase() }
    refreshVisible()
    if let new = new.repository, let old = old.repository, new.hasSameGitFacts(as: old) {
      keepSelection(previous: previous)
    } else {
      reselect(previous: previous)
    }
    settlePendingActivation()
  }

  private func refreshVisible() {
    queryKind = source.repository.map {
      WorktreeQueryClassifier.classify(query, rules: $0.rules, gitAnswer: branchNameAnswer)
    }
    let output = WorktreePaletteListBuilder.build(
      WorktreePaletteListBuilder.Input(
        source: source, category: category, query: query, queryKind: queryKind,
        gitAnswer: branchNameAnswer, provisionalName: provisionalName,
        mainAliases: Self.mainAliases, issueFilters: issueFilters,
        pullRequestFilters: pullRequestFilters))
    visibleSections = output.sections
    items = output.sections.flatMap(\.items)
    listSummary = output.summary
    updateSelectedItemPlan()
  }

  /// 入力の規則で選んだ Issue・PR の行が、作成行を出すかの答えを待っている。すべて・Branches では作成行が Issue・PR
  /// より先に選ばれるので、作成行が現れうる間は、選んでいる Issue・PR の行は決まっていない。
  var isItemRowAwaitingCreateRow: Bool {
    selectionFollowsInput && isCreateRowUndecided && selectedItem?.gitHubItem != nil
      && (category == .all || category == .branches)
  }

  /// 選んでいる行の用意の仕方を求め直す（変わったときだけ書く）。
  private func updateSelectedItemPlan() {
    let plan = selectedItem.flatMap(itemPlan)
    if plan != selectedItemPlan { selectedItemPlan = plan }
  }

  /// 本体の行に一致させる語（「本体」の全言語の表記）。
  private static let mainAliases = Language.allCases.map {
    L10n.string(.worktreePaletteMainTag, $0)
  }

  /// 決定の唯一の経路（↵ と行タップが共に通る）。入力ロック中・範囲外では実行しない。
  /// 選択を対象行へ確定してから、同じ行のアクションをそのまま実行する（選択更新と実行の対象がずれない）。
  /// 外（`onExecute`）へ渡すのは行き先と最初の入力の元だけ。ベースが「ほか…」の作成はベースを選ぶ画面へ入る。
  func activate(at index: Int) {
    guard !isLocked, items.indices.contains(index) else { return }
    select(index)
    switch items[index].action {
    case .open(let destination):
      onExecute(destination, nil)
    case .createBranch(let name):
      // 表示するかが決まらない作成行は、↵ と同じく作成の意図として保留する。
      guard !isCreateRowUndecided else {
        pendingActivation = .create(name: name)
        return
      }
      guard let choice = selectedBaseChoice else { return }
      guard let base = choice.base else { return enterBasePicker() }
      onExecute(.newBranch(name: name, base: base), nil)
    case .startItem:
      guard let item = items[index].gitHubItem, let start = itemStart(item) else { return }
      startItem(start)
    }
  }

  /// クリックした行を選ぶ（ペインも一覧へ移す）。
  func select(_ index: Int) {
    pane = .list
    selectionFollowsInput = false
    selected = index
  }

  /// 行を巡回する選択移動（端で wrap）。
  func move(_ direction: Int) {
    guard !items.isEmpty else { return }
    selectionFollowsInput = false
    selected = (selected + direction + items.count) % items.count
  }

  /// 先頭/末尾へジャンプ（d<0=先頭・d>=0=末尾。空は no-op）。
  func jump(_ d: Int) {
    guard !items.isEmpty else { return }
    selectionFollowsInput = false
    selected = d < 0 ? 0 : items.count - 1
  }

  /// GitHub の部分だけが変わった差し替え（一覧のページ・自分・PR の答えの到着）の後の選択。ユーザーが動かしたかに依らず
  /// 同じアクションの行を保ち、その行が無くなったときと、まだ何も選べていなかったときだけ規則で選ぶ——打ち終えて ↵ を
  /// 押す直前に届いたページで選択が別の行へ移り、別の Issue で起動するのを防ぐ。例外は、入力の規則に従っている間に、
  /// 打った番号（`#N`）とぴったり同じ番号の項目が届いたとき。打った番号そのものなので、それを選ぶ。
  /// 裏の更新はユーザーの意図ではないのでモダリティを奪わない（→ `ModalSelection.restore`。`reselect` も同じ）。
  private func keepSelection(previous action: WorktreePaletteAction?) {
    let exact = WorktreePaletteSelectionRule.exactNumberIndex(in: items, queryKind: queryKind)
    if selectionFollowsInput, let exact {
      selection.restore(exact)
    } else if let action, let index = items.firstIndex(where: { $0.action == action }) {
      selection.restore(index)
    } else {
      selection.restore(defaultSelection)
    }
  }

  /// git の事実か有効性の答えが変わった後の選択。入力の規則に従っている間はその規則を当て直すが、規則が Issue・PR の
  /// 行を選ぶときは、前に選択していた行が残っていればそれを保つ——GitHub だけの差し替えで保った行が、続く git の着地で
  /// 見ていない別の Issue・PR に移り、↵ の直前に別の項目で起動するのを防ぐ（作成行・本体・ブランチの行と、打った番号と
  /// ぴったり同じ番号の項目へは当て直す）。
  /// ユーザーが動かした後は、前に選択していた行を同じアクションで探し直す（裏の列挙の引き直しで行数が変わっても選択が
  /// 別の行を指さない）。見つからなければ範囲へ収める。
  private func reselect(previous action: WorktreePaletteAction?) {
    let kept = action.flatMap { action in items.firstIndex { $0.action == action } }
    if selectionFollowsInput {
      let index = defaultSelection
      let ruleSelectsItem =
        items.indices.contains(index) && items[index].gitHubItem != nil
        && index != WorktreePaletteSelectionRule.exactNumberIndex(in: items, queryKind: queryKind)
      selection.restore(ruleSelectsItem ? kept ?? index : index)
    } else {
      selection.restore(kept ?? min(selected, max(items.count - 1, 0)))
    }
  }

  /// 入力欄から query が変わった。ペインを一覧へ戻し、選択を入力の規則へ戻し、問うべき名前なら有効性を問う。
  func onQueryChanged() {
    pane = .list
    selectionFollowsInput = true
    selected = defaultSelection
    guard let name = WorktreeQueryClassifier.gitCheckName(query) else { return }
    onCheckBranchName(name)
  }

  /// 入力の規則による選択（→ `WorktreePaletteSelectionRule`）。
  private var defaultSelection: Int {
    WorktreePaletteSelectionRule.index(
      in: items, query: query, category: category, queryKind: queryKind)
  }

  /// 打った名前の有効性の答えが届いた。古い問い（今の入力と違う名前）への答えは捨てる。
  func applyBranchNameCheck(_ name: String, isValid: Bool) {
    guard name == WorktreeQueryClassifier.gitCheckName(query) else { return }
    let action = selectedItem?.action
    branchNameAnswer = (name, isValid)
    reselect(previous: action)
    settlePendingActivation()
  }

  /// 事実か選んだ名前が変わった。列を組み直し、選んだ役割が消えたら未選択へ戻す。
  private func reconcileBase() {
    baseChoices = WorktreeBaseChoices.build(
      facts: source.repository?.baseFacts, picked: pickedBase)
    if let role = selectedBaseRole, !baseChoices.contains(where: { $0.role == role }) {
      selectedBaseRole = nil
    }
  }

  // MARK: - カテゴリとペイン

  /// 左レールの切り替えをロックしている（作成中・保留した ↵ の待ち・最新化の確認・ベースを選ぶ画面・掃除の削除中
  /// と一部失敗）。git の外ではカテゴリが無い。
  var isCategoryLocked: Bool {
    isLocked || subscreen != nil
      || (category == .clean && clean.phase != .selecting) || source.repository == nil
  }

  /// 実効のペイン。切り替えをロックしている間は一覧として扱う（ロック中の左レールにフォーカスを残さない）。
  var activePane: WorktreePalettePane { isCategoryLocked ? .list : pane }

  /// 左レールのクリック。カテゴリを替え、ペインを一覧へ移す。
  func selectCategory(_ category: WorktreePaletteCategory) {
    guard !isCategoryLocked else { return }
    pane = .list
    setCategory(category)
  }

  /// 絞り込みチップのクリック。今のカテゴリ（Issues・PRs）のチップを切り替え、ペインを一覧へ移し、選択を入力の規則へ戻す。
  func toggleFilter(_ filter: GitHubItemFilter) {
    guard !isLocked else { return }
    switch category {
    case .issues: issueFilters.formSymmetricDifference([filter])
    case .pullRequests: pullRequestFilters.formSymmetricDifference([filter])
    case .all, .branches, .clean: return
    }
    pane = .list
    refreshVisible()
    selectionFollowsInput = true
    selected = defaultSelection
  }

  /// `⌘I`。一覧を操作していて、選んでいる行で最初の入力を渡すかを選べるときだけ、それを切り替える。
  func toggleFirstInput() {
    guard !isLocked, mode == .list, activePane == .list, offersFirstInput else { return }
    passesFirstInput.toggle()
  }

  /// 前／次のカテゴリ（端で回る）。
  func moveCategory(_ direction: Int) {
    guard !isCategoryLocked else { return }
    let all = WorktreePaletteCategory.allCases
    guard let index = all.firstIndex(of: category) else { return }
    setCategory(all[(index + direction + all.count) % all.count])
  }

  /// 左レールへ移る。
  func focusRail() {
    guard !isCategoryLocked else { return }
    pane = .rail
  }

  /// 一覧へ移る。
  func focusList() { pane = .list }

  /// カテゴリを替え、一覧の選択を入力の規則へ戻す。掃除への出入りではフォーカス先（入力欄かカードか）が替わる。
  private func setCategory(_ new: WorktreePaletteCategory) {
    guard new != category else { return }
    let crossesClean = (category == .clean) != (new == .clean)
    category = new
    refreshVisible()
    selectionFollowsInput = true
    selected = defaultSelection
    if crossesClean { focus() }
  }
}
