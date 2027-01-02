import Foundation

enum WorktreePalettePendingActivation: Equatable {
  case selection
  case create(name: String)
  case item(WorktreePaletteItemStart)
}

extension WorktreePaletteModel {
  var isLocked: Bool { isPreparing || hasPendingActivation }

  var isBusy: Bool { isLocked || clean.phase == .deleting || refresh?.isBusy == true }

  var hasLoadedOnce: Bool { source != .loading }

  var newBranchRules: WorktreeNewBranchRules? { source.repository?.rules }

  func activate() {
    guard mode == .list, !isLocked else { return }
    guard source.failure == nil else { return retryOpening() }
    switch activePane {
    case .rail: return focusList()
    case .filter: return toggleFocusedFilter()
    case .list: break
    }
    guard isSettled else {
      pendingActivation = .selection
      return settlePendingActivation()
    }
    activate(at: selected)
  }

  func retryOpening() {
    guard source.failure != nil else { return }
    branchNameAnswer = nil
    setSource(.loading)
    onRetryOpening()
    checkBranchName()
  }

  func escape() {
    switch mode {
    case .list:
      if !isLocked { onDismiss() }
    case .basePicker:
      exitBasePicker()
    case .clean:
      exitOrCancelClean()
    case .refresh:
      exitRefresh()
    }
  }

  var isSettled: Bool {
    guard hasLoadedOnce else { return false }
    guard isCreateRowUndecided else { return true }
    switch selectedItem?.action {
    case .createBranch, nil: return false
    case .open: return true
    case .startItem: return !isItemRowAwaitingCreateRow
    }
  }

  private var createIntentName: String? {
    switch selectedItem?.action {
    case .createBranch(let name): name
    case nil: query.trimmingCharacters(in: .whitespacesAndNewlines)
    case .open, .startItem: nil
    }
  }

  var isAwaitingRemoteBranches: Bool {
    guard case .create = pendingActivation else { return false }
    return newBranchRules?.remoteBranchesLanded == false
  }

  func settlePendingActivation() {
    switch pendingActivation {
    case nil:
      return
    case .selection:
      if isCreateRowUndecided, let name = createIntentName {
        pendingActivation = .create(name: name)
        return
      }
      guard isSettled else { return }
      pendingActivation = nil
      guard !items.isEmpty else { return }
      activate(at: selected)
    case .create(let name):
      guard !isCreateRowUndecided else { return }
      pendingActivation = nil
      let index =
        items.firstIndex { $0.action == .createBranch(name: name) }
        ?? items.firstIndex { item in
          guard case .open(.remoteBranch(let ref, _)) = item.action else { return false }
          return ref.branch == name
        }
      if let index { activate(at: index) }
    case .item(let start):
      guard source.repository?.planner.plan(for: start.subject) != .pending else { return }
      pendingActivation = nil
      startItem(start)
    }
  }
}
