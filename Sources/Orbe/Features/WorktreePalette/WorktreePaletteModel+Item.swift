import Foundation

/// Issue・PR の行から始める決定（対象と最初の入力の元）。預かったときも、この値で決着させる——一覧が伸びて行の
/// 位置が変わっても、閉じられた Issue が一覧から消えても、押した項目で決まる。
struct WorktreePaletteItemStart: Equatable {
  let subject: WorktreeBranchSubject
  let firstInput: WorktreePaletteFirstInput.Subject?
}

/// 選択中の行と、Issue・PR の行の決定・その行の用意の仕方。
extension WorktreePaletteModel {
  /// 選択中の行（フッターと下部プレビューが表示に使う）。
  var selectedItem: WorktreePaletteItem? {
    items.indices.contains(selected) ? items[selected] : nil
  }

  /// 一覧のリポジトリでの項目の ID。
  func itemID(_ item: GitHubOpenItem) -> GitHubItemID? {
    source.repository?.gitHub.repo.flatMap { GitHubItemID(repo: $0.value, number: item.number) }
  }

  /// 行の用意の仕方。Issue・PR の行でなければ nil。PR は一覧の元を組んだ時点の答え、Issue は今の決め方の材料で
  /// 求める（`issue/<番号>` が手元に無ければ、作成先の worktree のディレクトリがぶつからないかをファイルシステムで確かめる）。
  func itemPlan(_ row: WorktreePaletteItem) -> WorktreeBranchPlan? {
    switch row.kind {
    case .pullRequest(_, let plan):
      return plan
    case .issue(let item):
      guard let repository = source.repository, let id = itemID(item) else { return nil }
      return repository.planner.plan(for: .issue(id))
    case .directory, .main, .quickCreate, .create, .branch:
      return nil
    }
  }

  /// 項目から始める決定。最初の入力の元は `⌘I` がオンのときだけ持つ。
  func itemStart(_ item: GitHubOpenItem) -> WorktreePaletteItemStart? {
    guard let repo = source.repository?.gitHub.repo, let id = itemID(item),
      let subject = WorktreeBranchSubject(item, in: repo)
    else { return nil }
    return WorktreePaletteItemStart(
      subject: subject,
      firstInput: passesFirstInput
        ? WorktreePaletteFirstInput.Subject(item: id, kind: item.kind) : nil)
  }

  /// 今の決め方の材料で行き先を決めて始める。決まらなければ預かり（入力をロックし、決まった時点で決着させる）、
  /// 扱えなければ何もしない（理由は下部プレビューとフッターが言う）。作るのは Issue だけで、選んでいるベースから
  /// 作る（ベースが「ほか…」ならベースを選ぶ画面へ入る）。
  func startItem(_ start: WorktreePaletteItemStart) {
    guard let repository = source.repository else { return }
    switch repository.planner.plan(for: start.subject) {
    case .pending:
      pendingActivation = .item(start)
    case .unavailable:
      return
    case .open(let destination):
      onExecute(destination, start.firstInput)
    case .create(let name):
      guard let choice = selectedBaseChoice else { return }
      guard let base = choice.base else { return enterBasePicker() }
      onExecute(.newBranch(name: name, base: base), start.firstInput)
    }
  }

  /// 選んでいる行で、ベースを選べるか（作成・クイック作成の行と、これから作るか決まらない Issue の行）。
  var showsBaseChoices: Bool {
    if isCreateRowSelected { return true }
    guard case .issue = selectedItem?.kind else { return false }
    switch selectedItemPlan {
    case .create?, .pending?: return true
    case .open?, .unavailable?, nil: return false
    }
  }

  /// Issue・PR の行で預かった ↵ が、ブランチの答えを待っている。
  var isAwaitingItemBranch: Bool {
    if case .item = pendingActivation { return true }
    return false
  }

  /// 選んでいる行で、最初の入力を渡すか（下部プレビューの「プロンプトに渡す」のチェック）を選べるか。Issue・PR の
  /// 行で、起動先が agent で、扱えない項目でないとき。
  var offersFirstInput: Bool {
    guard selectedItem?.gitHubItem != nil, case .agent = selectedTarget else { return false }
    if case .unavailable? = selectedItemPlan { return false }
    return true
  }

  /// 「ブラウザで開く」。選択もペインも動かさず、パレットも閉じない。
  func openInBrowser(_ item: GitHubOpenItem) {
    guard let id = itemID(item) else { return }
    onOpenURL(id.url(kind: item.kind))
  }
}
