import Foundation

struct WorktreePaletteItemStart: Equatable {
  let subject: WorktreeBranchSubject
  let firstInput: WorktreePaletteFirstInput.Subject?
}

extension WorktreePaletteModel {
  var selectedItem: WorktreePaletteItem? {
    items.indices.contains(selected) ? items[selected] : nil
  }

  func itemID(_ item: GitHubOpenItem) -> GitHubItemID? {
    source.repository?.gitHub.repo.flatMap { GitHubItemID(repo: $0.value, number: item.number) }
  }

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

  func itemStart(_ item: GitHubOpenItem) -> WorktreePaletteItemStart? {
    guard let repo = source.repository?.gitHub.repo, let id = itemID(item),
      let subject = WorktreeBranchSubject(item, in: repo)
    else { return nil }
    return WorktreePaletteItemStart(
      subject: subject,
      firstInput: passesFirstInput
        ? WorktreePaletteFirstInput.Subject(item: id, kind: item.kind) : nil)
  }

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

  var showsBaseChoices: Bool {
    if isCreateRowSelected { return true }
    guard case .issue = selectedItem?.kind else { return false }
    switch selectedItemPlan {
    case .create?, .pending?: return true
    case .open?, .unavailable?, nil: return false
    }
  }

  var isAwaitingItemBranch: Bool {
    if case .item = pendingActivation { return true }
    return false
  }

  var offersFirstInput: Bool {
    guard selectedItem?.gitHubItem != nil, case .agent = selectedTarget else { return false }
    if case .unavailable? = selectedItemPlan { return false }
    return true
  }

  func openInBrowser(_ item: GitHubOpenItem) {
    guard let id = itemID(item) else { return }
    onOpenURL(id.url(kind: item.kind))
  }
}
