import Foundation
import OrbeEditorCore

@MainActor
final class UndoElement {
  private(set) var forward: EditBatch
  private(set) var backward: EditBatch?
  private(set) var kind: UndoKind
  let before: CursorList
  private(set) var after: CursorList
  private var base: TextRope?

  init(base: TextRope, forward: EditBatch, kind: UndoKind, before: CursorList, after: CursorList) {
    self.base = base
    self.forward = forward
    self.kind = kind
    self.before = before
    self.after = after
  }

  func append(_ batch: EditBatch, result: TextRope, kind: UndoKind, after: CursorList) {
    forward = forward.then(batch, result: result)
    self.kind = kind
    self.after = after
  }

  func close() {
    guard let base else { return }
    backward = forward.inverse(of: base)
    self.base = nil
  }
}

extension EditBatch {
  var newRangesContent: [ContiguousArray<UInt16>] { edits.map(\.replacement) }
}
