import SwiftUI

@Observable final class WorktreePaletteModel {

  private(set) var source: WorktreePaletteSource = .loading
  var category: WorktreePaletteCategory = .all
  var pane: WorktreePalettePane = .list
  var classification: [CleanRow]? {
    didSet { clean.apply(rows: classification ?? []) }
  }
  var classificationPending = false {
    didSet { clean.classificationPending = classificationPending }
  }
  let clean = WorktreeCleanModel()
  private(set) var subscreen: WorktreePaletteSubscreen?
  private var selection = ModalSelection(0) {
    didSet { updateSelectedItemPlan() }
  }
  var selectionFollowsInput = true
  let openedAt: Date
  private(set) var provisionalName: String?

  init(openedAt: Date = Date()) {
    self.openedAt = openedAt
  }

  var mode: WorktreePaletteMode {
    switch subscreen {
    case .refresh?: .refresh
    case .basePicker?: .basePicker
    case nil: category == .clean ? .clean : .list
    }
  }

  func enter(_ screen: WorktreePaletteSubscreen) {
    subscreen = screen
    focus()
  }

  func leaveSubscreen() {
    subscreen = nil
    focus()
  }

  var selected: Int {
    get { selection.value }
    set { selection.value = newValue }
  }

  var inputModality: InputModality {
    get { selection.modality }
    set { selection.modality = newValue }
  }

  func hoverSelect(_ index: Int) {
    guard !isLocked, items.indices.contains(index), inputModality == .pointer else { return }
    pane = .list
    selectionFollowsInput = false
    selection.hoverSelect(index)
  }
  private(set) var focusToken = 0

  var query = "" {
    didSet { refreshVisible() }
  }
  private(set) var queryKind: WorktreeQueryKind?
  var targets: [WorktreeLaunchTarget] = []
  var defaultTarget: WorktreeLaunchTarget?
  var selectedTargetIndex = 0
  private(set) var passesFirstInput = true
  var issueFilters: Set<GitHubItemFilter> = []
  var pullRequestFilters: Set<GitHubItemFilter> = []
  private(set) var selectedItemPlan: WorktreeBranchPlan?
  var errorMessage: String?
  var isPreparing = false
  var pendingActivation: WorktreePalettePendingActivation?
  var hasPendingActivation: Bool { pendingActivation != nil }

  var branchNameAnswer: (name: String, isValid: Bool)? {
    didSet { refreshVisible() }
  }
  var pickedBase: String? {
    didSet { reconcileBase() }
  }
  var selectedBaseRole: WorktreeBaseRole?
  private(set) var baseChoices: [WorktreeBaseChoice] = WorktreeBaseChoices.build(
    facts: nil, picked: nil)

  var onDismiss: () -> Void = {}
  var onRetryOpening: () -> Void = {}
  var onExecute: (WorktreeDestination, WorktreeFirstInput.Subject?) -> Void = { _, _ in }
  var onOpenURL: (URL) -> Void = { _ in }
  var onCheckBranchName: (String) -> Void = { _ in }
  var onCleanExecute: ([CleanDeleteRequest], CleanRunToken) -> Void = { _, _ in }
  var onOpenWorktree: (String) -> Void = { _ in }
  var onSettleStale: (WorktreePaletteStaleChoice, WorktreeBranchSync) -> Void = { _, _ in }

  func focus() { focusToken &+= 1 }

  private(set) var visibleSections: [WorktreePaletteSection] = []

  private(set) var items: [WorktreePaletteItem] = []

  private(set) var listSummary = WorktreePaletteListBuilder.Summary()

  var branchCount: Int? { listSummary.branchCount }

  func setSource(_ new: WorktreePaletteSource) {
    let old = source
    let previous = selectedItem?.action
    source = new
    let rules = new.repository?.rules
    if rules != old.repository?.rules {
      provisionalName = rules.flatMap {
        WorktreeProvisionalBranchName.make(at: openedAt, rules: $0)
      }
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

  func refreshVisible() {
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

  var isItemRowAwaitingCreateRow: Bool {
    selectionFollowsInput && isCreateRowUndecided && selectedItem?.gitHubItem != nil
      && (category == .all || category == .branches)
  }

  func footerError(_ l10n: LocalizationStore) -> String? {
    guard mode == .list else { return nil }
    if activePane == .list, case .unavailable(let reason)? = selectedItemPlan,
      case .worktreePathOccupied = reason
    {
      return reason.text(l10n, short: false)
    }
    return errorMessage
  }

  private func updateSelectedItemPlan() {
    let plan = selectedItem.flatMap(itemPlan)
    if plan != selectedItemPlan { selectedItemPlan = plan }
  }

  private static let mainAliases = Language.allCases.map {
    L10n.string(.worktreePaletteMainTag, $0)
  }

  func activate(at index: Int) {
    guard !isLocked, items.indices.contains(index) else { return }
    select(index)
    switch items[index].action {
    case .open(let destination):
      onExecute(destination, nil)
    case .createBranch(let name):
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

  func select(_ index: Int) {
    pane = .list
    selectionFollowsInput = false
    selected = index
  }

  func move(_ direction: Int) {
    if direction < 0, let first = listSummary.chipBar?.chips.first?.filter,
      items.isEmpty || selected == 0
    {
      focusFilter(first)
      return
    }
    guard !items.isEmpty else { return }
    selectionFollowsInput = false
    selected = (selected + direction + items.count) % items.count
  }

  func jump(_ d: Int) {
    guard !items.isEmpty else { return }
    selectionFollowsInput = false
    selected = d < 0 ? 0 : items.count - 1
  }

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

  func onQueryChanged() {
    pane = .list
    selectionFollowsInput = true
    selected = defaultSelection
    checkBranchName()
  }

  func checkBranchName() {
    guard let name = WorktreeQueryClassifier.gitCheckName(query) else { return }
    onCheckBranchName(name)
  }

  var defaultSelection: Int {
    WorktreePaletteSelectionRule.index(
      in: items, query: query, category: category, queryKind: queryKind)
  }

  func applyBranchNameCheck(_ name: String, isValid: Bool) {
    guard name == WorktreeQueryClassifier.gitCheckName(query) else { return }
    let action = selectedItem?.action
    branchNameAnswer = (name, isValid)
    reselect(previous: action)
    settlePendingActivation()
  }

  func toggleFirstInput() {
    guard !isLocked, mode == .list, activePane == .list, offersFirstInput else { return }
    passesFirstInput.toggle()
  }

  private func reconcileBase() {
    baseChoices = WorktreeBaseChoices.build(
      facts: source.repository?.baseFacts, picked: pickedBase)
    if let role = selectedBaseRole, !baseChoices.contains(where: { $0.role == role }) {
      selectedBaseRole = nil
    }
  }
}
