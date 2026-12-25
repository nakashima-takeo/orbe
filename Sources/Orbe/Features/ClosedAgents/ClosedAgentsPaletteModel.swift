import SwiftUI

@Observable final class ClosedAgentsPaletteModel {
  var onRestore: ((ClosedAgentItem) -> Void)?
  var onDismiss: (() -> Void)?

  let render = PaletteModel()

  private(set) var items: [ClosedAgentItem] = []
  private let localization: LocalizationStore

  init(localization: LocalizationStore = LocalizationStore(language: .systemDefault)) {
    self.localization = localization
    render.surface = .popup
    render.scrimStrength = .normal
    render.breadcrumb = "closed agents"
    render.hintKeys = [
      PaletteModel.HintKey(key: "↵", label: localization.string(.closedAgentsHintRestore)),
      PaletteModel.HintKey(key: "↑↓", label: localization.string(.closedAgentsHintSelect)),
      PaletteModel.HintKey(key: "esc", label: localization.string(.closedAgentsHintClose)),
    ]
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
    rebuild()
  }

  func focus() { render.focus() }

  func setItems(_ items: [ClosedAgentItem]) {
    let anchor =
      self.items.indices.contains(render.selected)
      ? self.items[render.selected].anchorKey : nil
    self.items = items
    rebuild()
    if let anchor, let i = items.firstIndex(where: { $0.anchorKey == anchor }) {
      render.restoreSelection(i)
      return
    }
    render.clampSelection()
  }

  func activate() {
    guard items.indices.contains(render.selected) else { return }
    onRestore?(items[render.selected])
  }

  private func rebuild() {
    render.rows =
      items.isEmpty
      ? [PaletteModel.RowItem(label: localization.string(.closedAgentsEmpty), enabled: false)]
      : items.map { item in
        PaletteModel.RowItem(
          label: item.title ?? TabTitle.fallback,
          customContent: AnyView(ClosedAgentRowView(item: item)))
      }
  }
}
