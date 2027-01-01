import SwiftUI

extension StatusRowView {
  @ViewBuilder func tabMenu(_ cell: TabStrip.Cell) -> some View {
    Button(l10n.string(.tabMenuResetAgentState)) {
      if let tabId = cell.tabId { model.onResetAgentState(tabId) }
    }
    .disabled(!cell.canResetAgentState || cell.tabId == nil)
    if let tabId = cell.tabId, !cell.queuedInstructions.isEmpty {
      Section(l10n.string(.tabMenuCancelInstruction)) {
        ForEach(cell.queuedInstructions) { instruction in
          Button(instruction.menuTitle) { model.onCancelInstruction(instruction.id, tabId) }
        }
      }
    }
  }
}

extension QueuedInstruction {
  private static let menuTitleLimit = 40

  var menuTitle: String {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let title = text.prefix { !$0.isNewline }.prefix(Self.menuTitleLimit)
    return title.endIndex == text.endIndex ? String(title) : "\(title)…"
  }
}
