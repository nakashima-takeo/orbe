import Foundation
import Observation

/// Stash ポップオーバーの選択・その場編集・送信。一覧の正本は会話の Stash（`HarnessStash`）が持つ。
///
/// 書いている文を捨てるのは `cancelEditing()` だけ。ほかの理由で編集が終わるときは `commitEditing()` で保存する。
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
  /// 編集欄を開いている行。
  private(set) var editedRow: Row?
  var editedText = ""
  private(set) var focusToken = 0
  private var selection: ModalSelection<Row>
  /// 選択中の行が消えたときに位置を引き継ぐための、直前の並び。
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

  /// 編集欄を開いている項目。
  var editedSeq: Int? {
    if case .item(let seq) = editedRow { return seq }
    return nil
  }

  var hasEditedText: Bool {
    !editedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  func focus() { focusToken &+= 1 }

  // MARK: - 選択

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

  /// 一覧の変化に選択を合わせる。選択中の項目が消えたら同じ位置の行へ移す。
  func syncRows() {
    let rows = Self.rows(of: items)
    defer { lastRows = rows }
    if !rows.contains(selection.value) {
      let index = lastRows.firstIndex(of: selection.value) ?? 0
      selection.restore(rows[min(index, rows.count - 1)])
    }
  }

  // MARK: - 操作

  /// `Enter`。項目は送信し、追加の行は追加欄を開く。
  func activate() {
    switch selection.value {
    case .item(let seq): send(seq: seq)
    case .add: beginEditing(.add)
    }
  }

  /// `→`。選択中の行の編集欄を開く。
  func openSelected() { beginEditing(selection.value) }

  func canSend(_ item: HarnessStashItem) -> Bool {
    stream.canSubmit(hasText: true, text: item.text)
  }

  /// 項目を会話へ送り、結果が見えるようにポップオーバーを閉じる。
  func send(seq: Int) {
    guard let item = stream.stash.item(seq: seq), canSend(item) else { return }
    stream.submit(.stash(item))
    onDismiss?()
  }

  func remove(seq: Int) {
    stream.removeStashItem(seq: seq)
    syncRows()
  }

  /// `⌃S`。編集中ならその文を、そうでなければ入力欄の文を保存し、どちらも無ければ閉じる。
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

  // MARK: - その場編集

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

  /// 書いた文を保存して一覧へ戻る。空白だけなら、項目は元の文のまま残し、追加はしない。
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

  /// 書いた文を捨てて一覧へ戻る。
  func cancelEditing() {
    guard editedRow != nil else { return }
    endEditing()
  }

  /// 主ボタンと `⌘↵`。項目は保存してから送り、追加は一覧へ加える。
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
