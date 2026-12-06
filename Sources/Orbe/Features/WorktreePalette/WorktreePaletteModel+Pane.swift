import Foundation

/// カテゴリ・ペイン（一覧 / 左レール / 絞り込みチップ）の移動とチップ切替。
extension WorktreePaletteModel {
  /// 左レールの切り替えをロックしている（作成中・保留した ↵ の待ち・最新化の確認・ベースを選ぶ画面・掃除の削除中
  /// と一部失敗）。git の外ではカテゴリが無い。
  var isCategoryLocked: Bool {
    isLocked || subscreen != nil
      || (category == .clean && clean.phase != .selecting) || source.repository == nil
  }

  /// 実効のペイン。ロック中や指しているチップが不在の間は一覧として扱う。
  var activePane: WorktreePalettePane {
    guard !isCategoryLocked else { return .list }
    if case .filter(let filter) = pane {
      let hasChip = listSummary.chipBar?.chips.contains { $0.filter == filter } == true
      return hasChip ? .filter(filter) : .list
    }
    return pane
  }

  /// キーボードフォーカス中の絞り込みチップ。
  var focusedFilter: GitHubItemFilter? {
    if case .filter(let filter) = activePane { return filter }
    return nil
  }

  /// 左レールのクリック。カテゴリを替え、ペインを一覧へ移す。
  func selectCategory(_ category: WorktreePaletteCategory) {
    guard !isCategoryLocked else { return }
    focusList()
    setCategory(category)
  }

  /// 絞り込みチップのクリック。今のカテゴリ（Issues・PRs）のチップを切り替え、ペインを一覧へ移し、選択を入力の規則へ戻す。
  func toggleFilter(_ filter: GitHubItemFilter) {
    applyFilterToggle(filter, keepingFocus: false)
  }

  /// フォーカス中の絞り込みチップをキーボードで切り替え、フィルターに留まる。
  func toggleFocusedFilter() {
    guard case .filter(let filter) = activePane else { return }
    applyFilterToggle(filter, keepingFocus: true)
  }

  private func applyFilterToggle(_ filter: GitHubItemFilter, keepingFocus: Bool) {
    guard !isLocked else { return }
    switch category {
    case .issues: issueFilters.formSymmetricDifference([filter])
    case .pullRequests: pullRequestFilters.formSymmetricDifference([filter])
    case .all, .branches, .clean: return
    }
    pane = keepingFocus ? .filter(filter) : .list
    refreshVisible()
    selectionFollowsInput = true
    selected = defaultSelection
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
    inputModality = .keyboard
  }

  /// 指定の絞り込みチップへ移る。
  func focusFilter(_ filter: GitHubItemFilter) {
    guard !isCategoryLocked,
      listSummary.chipBar?.chips.contains(where: { $0.filter == filter }) == true
    else { return }
    pane = .filter(filter)
    inputModality = .keyboard
  }

  /// 絞り込みチップ間を移動する。先頭からの左移動は左レールへ移り、末尾からの右移動は留まる。
  func moveFilter(_ direction: Int) {
    guard case .filter(let current) = activePane,
      let chips = listSummary.chipBar?.chips,
      let index = chips.firstIndex(where: { $0.filter == current })
    else { return }
    if direction < 0, index == 0 {
      focusRail()
      return
    }
    let next = index + direction
    guard chips.indices.contains(next) else { return }
    pane = .filter(chips[next].filter)
    inputModality = .keyboard
  }

  /// 一覧へ移る。
  func focusList() {
    pane = .list
    inputModality = .keyboard
  }

  /// カテゴリを替え、一覧の選択を入力の規則へ戻す。掃除への出入りではフォーカス先（入力欄かカードか）が替わる。
  private func setCategory(_ new: WorktreePaletteCategory) {
    guard new != category else { return }
    if case .filter = pane { pane = .list }
    let crossesClean = (category == .clean) != (new == .clean)
    category = new
    refreshVisible()
    selectionFollowsInput = true
    selected = defaultSelection
    if crossesClean { focus() }
  }
}
