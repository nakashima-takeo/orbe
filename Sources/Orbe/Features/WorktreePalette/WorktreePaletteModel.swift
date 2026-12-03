import SwiftUI

/// ⌘T で開く worktree パレットの表示状態（@Observable）。左レールのカテゴリと操作しているペインを持ち、一覧のソース
/// （`source`）から見える行を組み、⇥ 起動先切替・⇧⇥ ベース切替・決定の意図をクロージャで外へ配線する（取得は
/// provider、行の組み立ては `WorktreePaletteListBuilder`）。
@Observable final class WorktreePaletteModel {

  /// 一覧のソース（provider が組み直しのたびに 1 回だけ代入する）。
  var source: WorktreePaletteSource = .loading {
    didSet { sourceChanged(from: oldValue) }
  }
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
  /// 最新化画面の状態。入るたびにブランチの事実（遅れと相対日時）から作り直し、出るときに捨てる。
  private(set) var refresh: WorktreePaletteRefreshModel?
  /// ベースを選ぶ画面の状態。入るたびに候補から作り直し、出るときに捨てる。
  private(set) var basePicker: WorktreeBasePickerModel?
  /// 選択とホバー追従ガード（汎用パレットと共有する `ModalSelection`）。
  private var selection = ModalSelection(0)
  /// 選択が入力の規則（`defaultSelection`）に従っている。入力やカテゴリが変わると true になり、ユーザーが選択を
  /// 動かすと false になる——データの到着や有効性の答えで選択を動かしてよいのは、true の間だけ。
  private var selectionFollowsInput = true
  /// パレットを開いた時刻（仮の名前の生成に使う。開いている間は動かさない）。
  let openedAt: Date
  /// クイック作成で作る仮の名前。作成行の規則が変わったときだけ作り直す——下部プレビューに出す名前と、↵ で
  /// 作る名前を同じ値にする。
  private(set) var provisionalName: String?

  init(openedAt: Date = Date()) {
    self.openedAt = openedAt
  }

  /// 右ペインの中身。最新化・ベースを選ぶ画面のモデルがあればその画面、無ければカテゴリが決める。
  var mode: WorktreePaletteMode {
    if refresh != nil { return .refresh }
    if basePicker != nil { return .basePicker }
    return category == .clean ? .clean : .list
  }

  /// git の列挙が一度完了した（false の間はスケルトン行を出す）。
  var hasLoadedOnce: Bool { source != .loading }

  /// 作成行の名前と作成先の衝突の規則。リポジトリでなければ nil。
  var newBranchRules: WorktreeNewBranchRules? { source.repository?.rules }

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
  /// ⇥ で巡回する選択起動先の index。初期は先頭。書くのは起動先の操作だけ。
  var selectedTargetIndex = 0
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
  /// プライマリ実行（↵／行タップ）。行き先を解決して agent を起動する。呼ぶのは `activate(at:)` だけ。
  var onExecute: (WorktreeDestination) -> Void = { _ in }
  /// 入力が変わった。その名前がブランチ名として有効かを問う（答えは `applyBranchNameCheck`）。
  var onCheckBranchName: (String) -> Void = { _ in }
  /// 掃除の削除を実行する（⌘↵ と失敗分の再試行が共に通る）。中断用のトークンも一緒に渡す。
  var onCleanExecute: ([CleanDeleteRequest], CleanRunToken) -> Void = { _, _ in }
  /// 掃除の失敗行をタブで開く。パスは解決済み（既存 worktree）なので `prepareDirectory` を通らない。
  var onOpenWorktree: (String) -> Void = { _ in }
  /// 最新化画面の決定。選んだ作り方で用意して起動する（最新化して／そのまま）。
  var onSettleStale: (WorktreePaletteStaleChoice, WorktreeBranchSync) -> Void = { _, _ in }

  /// 入力を受け付けない状態（作成中／保留した ↵ の待ち）。
  var isLocked: Bool { isPreparing || hasPendingActivation }

  /// scrim で閉じさせない状態（入力ロック中／掃除の削除実行中／最新化中）。
  var isBusy: Bool { isLocked || clean.phase == .deleting || refresh?.isBusy == true }

  /// 最新化画面へ入る。Enter の解決経路が「fast-forward できる遅れ（upstream より遅れていて分岐していない）」を返したときだけ来る（判定は provider）。
  /// 画面はブランチの事実（遅れと相対日時）だけから組む——どの行から入ったかに依らない。
  func enterRefresh(sync: WorktreeBranchSync, relativeDate: String) {
    refresh = WorktreePaletteRefreshModel(sync: sync, relativeDate: relativeDate)
    focus()
  }

  /// 最新化画面の esc。選択・失敗では一覧へ戻る（カーソルは入った行のまま）。busy は無反応。
  func exitRefresh() {
    guard let refresh, !refresh.isBusy else { return }
    leaveRefresh()
  }

  /// 作成の失敗を処理する唯一の経路（一覧の Enter・そのまま作成・最新化後の作成が共に通る）。
  /// 理由はフッタに赤で出し、最新化画面に居たなら一覧へ戻す——ff は済んでいるので画面に残す事実が無い。
  func failPreparation(_ message: String) {
    isPreparing = false
    errorMessage = message
    if refresh != nil { leaveRefresh() }
  }

  private func leaveRefresh() {
    refresh = nil
    focus()
  }

  /// ベースを選ぶ画面へ入る。フォーカス先は一覧と同じ入力欄のまま（中身だけが替わる）。
  func enterBasePicker() {
    basePicker = WorktreeBasePickerModel(candidates: source.repository?.baseCandidates ?? [])
    focus()
  }

  /// ベースを選ぶ画面の esc。選ばずに戻る。
  func exitBasePicker() {
    basePicker = nil
    focus()
  }

  /// ベースを選ぶ画面の ↵。カーソルのブランチをベースに決めて一覧へ戻る。
  func confirmBasePick() {
    guard let name = basePicker?.selectedItem?.name else { return }
    pickBase(name)
    exitBasePicker()
  }

  /// キー操作を受けるため focusToken を進めて first responder を確定させる。
  func focus() { focusToken &+= 1 }

  /// 可視セクション。一覧のソース・カテゴリ・入力・有効性の答えの変化時に 1 回だけ計算して保持する——1 回の打鍵で
  /// 何度も読まれるので、読むたびに全行を照合し直すと件数が千を超えたとき打鍵がもたつく。
  private(set) var visibleSections: [WorktreePaletteSection] = []

  /// 可視行を平坦化（選択・フッター連動・スクロールの単位）。
  private(set) var items: [WorktreePaletteItem] = []

  /// 左レールのすべて・Branches の件数。リポジトリでなければ nil。
  private(set) var branchCount: Int?

  /// 左レールの掃除の件数（安全群の件数）。分類の完了前は nil。
  var cleanCandidateCount: Int? { classification.map(WorktreeCleanClassifier.candidateCount) }

  private func sourceChanged(from old: WorktreePaletteSource) {
    let rules = source.repository?.rules
    if rules != old.repository?.rules {
      provisionalName = rules.map { WorktreeProvisionalBranchName.make(at: openedAt, rules: $0) }
    }
    if source.repository?.baseFacts != old.repository?.baseFacts { reconcileBase() }
    refreshVisible()
  }

  private func refreshVisible() {
    queryKind = source.repository.map {
      WorktreeQueryClassifier.classify(query, rules: $0.rules, gitAnswer: branchNameAnswer)
    }
    let output = WorktreePaletteListBuilder.build(
      WorktreePaletteListBuilder.Input(
        source: source, category: category, query: query, queryKind: queryKind,
        gitAnswer: branchNameAnswer, provisionalName: provisionalName,
        mainAliases: Self.mainAliases))
    visibleSections = output.sections
    items = output.sections.flatMap(\.items)
    branchCount = output.branchCount
  }

  /// 本体の行に一致させる語（「本体」の全言語の表記）。
  private static let mainAliases = Language.allCases.map {
    L10n.string(.worktreePaletteMainTag, $0)
  }

  /// 選択中の行（フッターと下部プレビューが表示に使う）。
  var selectedItem: WorktreePaletteItem? {
    items.indices.contains(selected) ? items[selected] : nil
  }

  /// 決定の唯一の経路（↵ と行タップが共に通る）。入力ロック中・範囲外では実行しない。
  /// 選択を対象行へ確定してから、同じ行のアクションをそのまま実行する（選択更新と実行の対象がずれない）。
  /// 外（`onExecute`）へ渡すのは行き先だけ。ベースが「ほか…」の作成はベースを選ぶ画面へ入る。
  func activate(at index: Int) {
    guard !isLocked, items.indices.contains(index) else { return }
    select(index)
    switch items[index].action {
    case .open(let destination):
      onExecute(destination)
    case .createBranch(let name):
      // 表示するかが決まらない作成行は、↵ と同じく作成の意図として保留する。
      guard !isCreateRowUndecided else {
        pendingActivation = .create(name: name)
        return
      }
      guard let choice = selectedBaseChoice else { return }
      guard let base = choice.base else { return enterBasePicker() }
      onExecute(.newBranch(name: name, base: base))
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

  /// 一覧のソースの差し替え後の選択復元。入力の規則に従っている間はその規則を当て直し、ユーザーが動かした
  /// 後は差し替え前に選択していた行を同じアクションで探し直す（裏の列挙の引き直しで行数が変わっても選択が
  /// 別の行を指さない）。見つからなければ範囲へ収める。最後に保留した ↵ を決着させる。
  /// 裏の更新はユーザーの意図ではないのでモダリティを奪わない（→ `ModalSelection.restore`）。
  func restoreSelection(matching action: WorktreePaletteAction?) {
    reselect(previous: action)
    settlePendingActivation()
  }

  private func reselect(previous action: WorktreePaletteAction?) {
    if selectionFollowsInput {
      selection.restore(defaultSelection)
    } else if let action, let index = items.firstIndex(where: { $0.action == action }) {
      selection.restore(index)
    } else {
      selection.restore(min(selected, max(items.count - 1, 0)))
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

  /// 入力の規則による選択。入力が空なら先頭の行。既存一致ならその名前のブランチの行、無ければ一致した既存の
  /// 行の先頭、それも無ければ作成行。
  private var defaultSelection: Int {
    if case .existing(let name) = queryKind,
      let index = items.firstIndex(where: { $0.isBranch(named: name) })
    {
      return index
    }
    return items.firstIndex { !$0.isCreate } ?? 0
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
    isLocked || refresh != nil || basePicker != nil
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

extension WorktreePaletteItem {
  /// その名前のブランチの行か（本体が checkout しているブランチ・ブランチ名・リモートブランチが作るローカル名）。
  func isBranch(named name: String) -> Bool {
    switch kind {
    case .main(let main): main.branch == name
    case .branch(let item):
      if item.name == name {
        true
      } else if case .remoteBranch = item.destination {
        GitBranch.localName(fromRemote: item.name) == name
      } else {
        false
      }
    case .directory, .quickCreate, .create: false
    }
  }
}
