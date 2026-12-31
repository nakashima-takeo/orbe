import SwiftUI

@Observable final class WorkspacePaletteModel {
  struct LiveState: Equatable {
    var rollup: [(state: String, count: Int)]
    var dormant: Bool

    static func == (a: Self, b: Self) -> Bool {
      a.dormant == b.dormant && a.rollup.elementsEqual(b.rollup, by: ==)
    }
  }

  struct Item {
    let index: Int
    let name: String
    let isActive: Bool
    let dir: String
    let canSetDir: Bool
    let canClose: Bool
    var live: LiveState
  }

  var onSwitch: ((Int) -> Void)?
  var onCreateFlow: ((String?) -> Void)?
  var onRename: ((Int, String) -> Void)?
  var onSetDir: ((Int, String) -> Void)?
  var onClose: ((Int) -> Void)?
  var onDismiss: (() -> Void)?

  private enum Mode {
    case list
    case submenu(Int)
    case rename(Int)
    case setDir(Int)
  }
  private enum Entry {
    case workspace(Item)
    case createFlow(seed: String?)
    case action(Action)
  }
  private enum Action { case rename, setDir, close }

  let render = PaletteModel()
  private(set) var items: [Item] = []
  private var mode: Mode = .list
  private var entries: [Entry] = []
  private let localization: LocalizationStore

  init(localization: LocalizationStore) {
    self.localization = localization
    render.scrimStrength = .normal
    render.onScrimTap = { [weak self] in self?.onDismiss?() }
    render.onTapRow = { [weak self] i in
      self?.render.selected = i
      self?.activate()
    }
    render.onUp = { [weak self] in self?.moveSelection(-1) }
    render.onDown = { [weak self] in self?.moveSelection(1) }
    render.onJumpTop = { [weak self] in self?.jumpSelection(-1) }
    render.onJumpBottom = { [weak self] in self?.jumpSelection(1) }
    render.onActivate = { [weak self] in self?.activate() }
    render.onLeft = { [weak self] in self?.goBack() }
    render.onRight = { [weak self] in self?.tryDrillIn() ?? false }
    render.onEscape = { [weak self] in self?.goBack() }
    render.onQueryChange = { [weak self] in self?.queryChanged() }
    rebuild()
  }

  func focus() { render.focus() }

  func setItems(_ items: [Item], resetToActive: Bool = false) {
    self.items = items
    if case .list = mode, !resetToActive {
      rebuild()
    } else {
      setMode(.list)
    }
    if resetToActive { selectActiveRow() }
  }

  func updateLiveStates(_ states: [LiveState]) {
    var updated = items
    var changed = false
    for i in updated.indices {
      guard states.indices.contains(updated[i].index), updated[i].live != states[updated[i].index]
      else { continue }
      updated[i].live = states[updated[i].index]
      changed = true
    }
    guard changed else { return }
    items = updated
    if case .list = mode { rebuild() }
  }

  func selectActiveRow() { render.selected = activeRow() }

  private var fieldNavigates: Bool {
    switch mode {
    case .rename, .setDir: return false
    default: return true
    }
  }

  private func moveSelection(_ d: Int) {
    if fieldNavigates { render.move(d) }
  }

  private func jumpSelection(_ d: Int) {
    if fieldNavigates { render.jump(d) }
  }

  private func tryDrillIn() -> Bool {
    guard fieldNavigates else { return false }
    drillIn()
    return true
  }

  private func setMode(_ m: Mode) {
    mode = m
    render.selected = 0
    render.query = ""
    rebuild()
    focus()
  }

  private func name(of index: Int) -> String {
    items.first(where: { $0.index == index })?.name ?? ""
  }

  private func dir(of index: Int) -> String {
    items.first(where: { $0.index == index })?.dir ?? ""
  }

  private func rebuild() {
    switch mode {
    case .list:
      let query = render.query.trimmingCharacters(in: .whitespaces)
      let matched =
        query.isEmpty ? items : items.filter { $0.name.localizedCaseInsensitiveContains(query) }
      entries = matched.map { .workspace($0) }
      let seed = (!query.isEmpty && !items.contains { $0.name == query }) ? query : nil
      entries.append(.createFlow(seed: seed))
    case .submenu(let idx):
      let item = items.first { $0.index == idx }
      entries = [.action(.rename)]
      if item?.canSetDir == true { entries.append(.action(.setDir)) }
      if item?.canClose == true { entries.append(.action(.close)) }
    case .rename, .setDir:
      entries = []
    }
    renderRows()
  }

  private func renderRows() {
    switch mode {
    case .list:
      render.fieldVisible = true
      render.placeholder = localization.string(.wsPalettePlaceholder)
      render.breadcrumb = nil
      render.hint = localization.string(.wsPaletteHintList)
    case .submenu(let idx):
      render.fieldVisible = false
      render.breadcrumb = "‹ " + name(of: idx)
      render.hint = localization.string(.wsPaletteHintSubmenu)
    case .rename:
      render.fieldVisible = true
      render.placeholder = localization.string(.wsRenamePlaceholder)
      render.breadcrumb = nil
      render.hint = localization.string(.wsRenameHint)
    case .setDir:
      render.fieldVisible = true
      render.placeholder = localization.string(.wsSetDirPlaceholder)
      render.breadcrumb = nil
      render.hint = localization.string(.wsSetDirHint)
    }
    render.rows = entries.map { entry in
      switch entry {
      case .workspace(let it):
        return PaletteModel.RowItem(
          label: it.name, dimmed: it.live.dormant,
          customContent: AnyView(
            WorkspaceSwitcherRow(
              name: it.name, rollup: it.live.rollup,
              path: (it.dir as NSString).abbreviatingWithTildeInPath)))
      case .createFlow(let seed):
        let label =
          seed.map { localization.format(.wsCreateFlowRowNamed, $0) }
          ?? localization.string(.wsCreateFlowRow)
        return PaletteModel.RowItem(label: label, createStyle: true)
      case .action(let a):
        let label: String = {
          switch a {
          case .rename: return localization.string(.wsActionRename)
          case .setDir: return localization.string(.wsActionSetDir)
          case .close: return localization.string(.wsActionClose)
          }
        }()
        return PaletteModel.RowItem(label: label)
      }
    }
    render.clampSelection()
  }

  func activate() {
    switch mode {
    case .list:
      guard entries.indices.contains(render.selected) else { return }
      switch entries[render.selected] {
      case .workspace(let it): onSwitch?(it.index)
      case .createFlow(let seed): onCreateFlow?(seed)
      case .action: break
      }
    case .submenu(let idx):
      guard entries.indices.contains(render.selected),
        case .action(let a) = entries[render.selected]
      else { return }
      switch a {
      case .rename: beginRename(idx)
      case .setDir: beginSetDir(idx)
      case .close: onClose?(idx)
      }
    case .rename(let idx):
      let newName = render.query.trimmingCharacters(in: .whitespaces)
      if !newName.isEmpty { onRename?(idx, newName) }
      setMode(.list)
    case .setDir(let idx):
      let newDir = render.query.trimmingCharacters(in: .whitespaces)
      if !newDir.isEmpty { onSetDir?(idx, newDir) }
      setMode(.list)
    }
  }

  private func activeRow() -> Int {
    entries.firstIndex {
      if case .workspace(let it) = $0 { return it.isActive }
      return false
    } ?? 0
  }

  func drillIn() {
    guard case .list = mode, entries.indices.contains(render.selected),
      case .workspace(let it) = entries[render.selected]
    else { return }
    setMode(.submenu(it.index))
  }

  func goBack() {
    switch mode {
    case .list: onDismiss?()
    case .submenu: setMode(.list)
    case .rename(let idx), .setDir(let idx): setMode(.submenu(idx))
    }
  }

  func queryChanged() {
    if case .list = mode {
      render.selected = 0
      rebuild()
    }
  }

  private func beginRename(_ idx: Int) {
    setMode(.rename(idx))
    render.query = name(of: idx)
  }

  private func beginSetDir(_ idx: Int) {
    setMode(.setDir(idx))
    render.query = dir(of: idx)
  }
}

extension Workspace {
  func paletteLiveState(adding waits: [ConversationWait]) -> WorkspacePaletteModel.LiveState {
    let dormantCount = dormantAgentCount()
    return WorkspacePaletteModel.LiveState(
      rollup: AgentRollup.ordered(agentCounts(adding: waits))
        + (dormantCount > 0 ? [(state: "dormant", count: dormantCount)] : []),
      dormant: !activated)
  }
}
