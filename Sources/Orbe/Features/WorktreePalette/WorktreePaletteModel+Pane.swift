import Foundation

extension WorktreePaletteModel {
  var isCategoryLocked: Bool {
    isLocked || subscreen != nil
      || (category == .clean && clean.phase != .selecting) || source.repository == nil
  }

  var activePane: WorktreePalettePane {
    guard !isCategoryLocked else { return .list }
    if case .filter(let filter) = pane {
      let hasChip = listSummary.chipBar?.chips.contains { $0.filter == filter } == true
      return hasChip ? .filter(filter) : .list
    }
    return pane
  }

  var focusedFilter: GitHubItemFilter? {
    if case .filter(let filter) = activePane { return filter }
    return nil
  }

  func selectCategory(_ category: WorktreePaletteCategory) {
    guard !isCategoryLocked else { return }
    focusList()
    setCategory(category)
  }

  func toggleFilter(_ filter: GitHubItemFilter) {
    applyFilterToggle(filter, keepingFocus: false)
  }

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

  func moveCategory(_ direction: Int) {
    guard !isCategoryLocked else { return }
    let all = WorktreePaletteCategory.allCases
    guard let index = all.firstIndex(of: category) else { return }
    setCategory(all[(index + direction + all.count) % all.count])
  }

  func focusRail() {
    guard !isCategoryLocked else { return }
    pane = .rail
    inputModality = .keyboard
  }

  func focusFilter(_ filter: GitHubItemFilter) {
    guard !isCategoryLocked,
      listSummary.chipBar?.chips.contains(where: { $0.filter == filter }) == true
    else { return }
    pane = .filter(filter)
    inputModality = .keyboard
  }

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

  func focusList() {
    pane = .list
    inputModality = .keyboard
  }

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
