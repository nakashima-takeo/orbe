import SwiftUI

@Observable final class ClosedAgentsPaletteModel {
  var onRestore: ((ClosedAgentItem) -> Void)?
  var onDismiss: (() -> Void)?

  let render = PaletteModel()

  private(set) var rows: [ClosedAgentRow] = []
  private var items: [ClosedAgentItem]?
  private let localization: LocalizationStore

  init(localization: LocalizationStore = LocalizationStore(language: .systemDefault)) {
    self.localization = localization
    render.surface = .popup
    render.scrimStrength = .normal
    render.fieldVisible = true
    render.placeholder = localization.string(.closedAgentsPlaceholder)
    render.hintKeys = [
      PaletteModel.HintKey(key: "↵", label: localization.string(.closedAgentsHintRestore)),
      PaletteModel.HintKey(key: "↑↓", label: localization.string(.closedAgentsHintSelect)),
      PaletteModel.HintKey(key: "esc", label: localization.string(.closedAgentsHintClose)),
    ]
    render.sidePane = { [weak self] selected in
      AnyView(ClosedAgentDetailView(item: self?.row(at: selected)?.item, match: self?.match))
    }
    render.onScrimTap = { [weak self] in self?.onDismiss?() }
    render.onTapRow = { [weak self] i in
      self?.render.selected = i
      self?.activate()
    }
    render.onUp = { [weak self] in self?.render.move(-1) }
    render.onDown = { [weak self] in self?.render.move(1) }
    render.onJumpTop = { [weak self] in self?.render.jump(-1) }
    render.onJumpBottom = { [weak self] in self?.render.jump(1) }
    render.onActivate = { [weak self] in self?.activate() }
    render.onEscape = { [weak self] in self?.onDismiss?() }
    render.onQueryChange = { [weak self] in self?.queryChanged() }
  }

  func focus() { render.focus() }

  func setItems(_ items: [ClosedAgentItem]?) {
    guard items != self.items else { return }
    let anchor = row(at: render.selected)?.item.anchorKey
    self.items = items
    rebuild()
    if let i = rows.firstIndex(where: { $0.item.anchorKey == anchor }) {
      render.restoreSelection(i)
    } else {
      render.clampSelection()
    }
  }

  func activate() {
    guard let row = row(at: render.selected) else { return }
    onRestore?(row.item)
  }

  private var match: ClosedAgentMatch? { ClosedAgentMatch(render.query) }

  private func row(at index: Int) -> ClosedAgentRow? {
    rows.indices.contains(index) ? rows[index] : nil
  }

  private func queryChanged() {
    rebuild()
    render.selected = 0
    render.requestScrollEdge(.top)
  }

  private func rebuild() {
    guard let items else {
      rows = []
      render.rows = []
      return
    }
    let match = match
    rows = ClosedAgentRow.rows(items, matching: match)
    if rows.isEmpty {
      let note = localization.string(items.isEmpty ? .closedAgentsEmpty : .closedAgentsNoMatch)
      render.rows = [PaletteModel.RowItem(label: note, enabled: false)]
    } else {
      render.rows = rows.map { row in
        PaletteModel.RowItem(
          label: row.item.heading,
          customContent: AnyView(ClosedAgentRowView(row: row, match: match)),
          stableId: row.item.anchorKey)
      }
    }
  }
}
