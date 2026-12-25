import SwiftUI

@Observable final class AttentionPaletteModel {
  var onFocusRow: ((AttentionRow) -> Void)?
  var onDismiss: (() -> Void)?

  let render = PaletteModel()
  private var rows: [AttentionRow] = []
  private let localization: LocalizationStore

  init(localization: LocalizationStore = LocalizationStore(language: .systemDefault)) {
    self.localization = localization
    render.breadcrumb = "attention"
    render.headerPills = [PaletteModel.HeaderPill(label: "⌘⌘")]
    render.surface = .popup
    render.scrimStrength = .normal
    render.hintKeys = [
      PaletteModel.HintKey(key: "↵", label: localization.string(.attentionHintJump)),
      PaletteModel.HintKey(key: "↑↓", label: localization.string(.attentionHintSelect)),
      PaletteModel.HintKey(key: "esc", label: localization.string(.attentionHintClose)),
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

  func setRows(_ rows: [AttentionRow]) {
    let anchor =
      self.rows.indices.contains(render.selected) ? self.rows[render.selected].tabId : nil
    self.rows = rows
    rebuild()
    if let anchor, let i = rows.firstIndex(where: { $0.tabId == anchor }) {
      render.restoreSelection(i)
      return
    }
    render.clampSelection()
  }

  func activate() {
    guard rows.indices.contains(render.selected) else { return }
    onFocusRow?(rows[render.selected])
  }

  private func rebuild() {
    render.rows =
      rows.isEmpty
      ? [PaletteModel.RowItem(label: localization.string(.attentionEmpty), enabled: false)]
      : rows.map { row in
        PaletteModel.RowItem(
          label: "\(row.workspaceName) › \(row.tabTitle)",
          customContent: AnyView(AttentionRowView(row: row)))
      }
  }
}
