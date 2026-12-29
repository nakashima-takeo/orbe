import Foundation
import Observation

@MainActor
@Observable
final class HarnessStashPopoverModel {
  enum Row: Hashable {
    case item(seq: Int)
    case add
  }

  let workspaceId: UUID
  let tabId: Int
  let stream: HarnessStreamModel
  private(set) var editedRow: Row?
  var editedText = ""
  private(set) var focusToken = 0
  private var selection: ModalSelection<Row>
  @ObservationIgnored private var lastRows: [Row]
  @ObservationIgnored weak var editorTextView: MessageTextView?
  var onDismiss: (() -> Void)?

  init(workspaceId: UUID, tabId: Int, stream: HarnessStreamModel) {
    self.workspaceId = workspaceId
    self.tabId = tabId
    self.stream = stream
    let rows = Self.rows(of: stream.displayedStashItems)
    lastRows = rows
    selection = ModalSelection(rows[0])
  }

  var items: [HarnessStashItem] { stream.displayedStashItems }
  var selectedRow: Row { selection.value }
  var modality: InputModality {
    get { selection.modality }
    set { selection.modality = newValue }
  }

  var editedSeq: Int? {
    if case .item(let seq) = editedRow { return seq }
    return nil
  }

  var hasEditedText: Bool {
    !editedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  func focus() { focusToken &+= 1 }

  func move(_ direction: Int) {
    let rows = Self.rows(of: items)
    let index = rows.firstIndex(of: selection.value) ?? 0
    selection.value = rows[(index + direction + rows.count) % rows.count]
  }

  func jump(_ direction: Int) {
    let rows = Self.rows(of: items)
    selection.value = direction < 0 ? rows[0] : rows[rows.count - 1]
  }

  func hover(_ row: Row) {
    if editedRow == nil { selection.hoverSelect(row) }
  }

  func syncRows() {
    let rows = Self.rows(of: items)
    defer { lastRows = rows }
    if !rows.contains(selection.value) {
      let index = lastRows.firstIndex(of: selection.value) ?? 0
      selection.restore(rows[min(index, rows.count - 1)])
    }
  }

  func activate() {
    switch selection.value {
    case .item(let seq): send(seq: seq)
    case .add: beginEditing(.add)
    }
  }

  func openSelected() { beginEditing(selection.value) }

  func canSend(_ item: HarnessStashItem) -> Bool {
    stream.canSubmit(hasText: true, text: item.text)
  }

  func send(seq: Int) {
    guard let item = stream.stash.item(seq: seq), canSend(item) else { return }
    stream.submit(.stash(item))
    onDismiss?()
  }

  func remove(seq: Int) {
    stream.stash.remove(seq: seq)
    syncRows()
  }

  func handleStashKey() {
    if editedRow != nil {
      commitEditing()
    } else if stream.canStashComposer {
      stream.stashComposer()
      syncRows()
    } else {
      onDismiss?()
    }
  }

  func beginEditing(_ row: Row) {
    commitEditing()
    switch row {
    case .item(let seq):
      guard let item = stream.stash.item(seq: seq) else { return }
      editedText = item.text
    case .add:
      editedText = ""
    }
    editedRow = row
    selection.value = row
    focus()
  }

  func commitEditing() {
    guard let row = editedRow else { return }
    editorTextView?.confirmComposition()
    switch row {
    case .item(let seq):
      stream.stash.update(seq: seq, text: editedText)
    case .add:
      if let added = stream.stash.add(editedText) { selection.value = .item(seq: added.seq) }
    }
    endEditing()
  }

  func cancelEditing() {
    guard editedRow != nil else { return }
    endEditing()
  }

  func submitEditing() {
    editorTextView?.confirmComposition()
    guard canSubmitEditing else { return }
    let seq = editedSeq
    commitEditing()
    if let seq { send(seq: seq) }
  }

  var canSubmitEditing: Bool {
    guard editedRow != nil, hasEditedText else { return false }
    return editedSeq == nil || stream.canSubmit(hasText: true, text: editedText)
  }

  private func endEditing() {
    editedRow = nil
    editedText = ""
    syncRows()
    focus()
  }

  private static func rows(of items: [HarnessStashItem]) -> [Row] {
    items.map { .item(seq: $0.seq) } + [.add]
  }
}
