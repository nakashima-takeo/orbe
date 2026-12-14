import Foundation
import OrbeEditorCore

/// ハンク 1 つの行スタイル 3 種（追加・削除・詰め物）。
struct StageRowStyles {
  let added: Int
  let removed: Int
  let pad: Int

  static func forTwoWay(_ bucket: DiffStageBucket) -> StageRowStyles {
    bucket == .staged
      ? StageRowStyles(
        added: DiffStyle.stagedAdded, removed: DiffStyle.stagedRemoved, pad: DiffStyle.stagedPad)
      : StageRowStyles(added: DiffStyle.added, removed: DiffStyle.removed, pad: DiffStyle.pad)
  }

  static let overlapStaged = StageRowStyles(
    added: DiffStyle.stepStagedAdded, removed: DiffStyle.stepStagedRemoved,
    pad: DiffStyle.stepStagedPad)
  static let overlapUnstaged = StageRowStyles(
    added: DiffStyle.stepUnstagedAdded, removed: DiffStyle.stepUnstagedRemoved,
    pad: DiffStyle.stepUnstagedPad)
}

/// ハンク 1 つの表示行範囲と版行範囲の対応。
struct StageHunkMap {
  let bucket: DiffStageBucket
  let valid: DiffStage.ValidLines
  let oldDisplay: Range<Int>
  let newDisplay: Range<Int>
  let oldModel: Range<Int>
  let newModel: Range<Int>

  init(
    bucket: DiffStageBucket, valid: DiffStage.ValidLines,
    oldDisplay: Range<Int>, newDisplay: Range<Int>,
    model: (old: Range<Int>, new: Range<Int>)? = nil
  ) {
    self.bucket = bucket
    self.valid = valid
    self.oldDisplay = oldDisplay
    self.newDisplay = newDisplay
    self.oldModel = model?.old ?? oldDisplay
    self.newModel = model?.new ?? newDisplay
  }
}

/// 1 行分のガター・番号選択属性の束。
struct StageGutterAttrs {
  var fill: Int?
  var buttons: GutterButtons?
  var selectGroup: Int?
}

/// 文書行の区間ビルダー。直前区間と属性が一致しボタン無しの行は区間を増やさずに引き継ぐ。
struct StageSpanWriter {
  let limit: Int
  private(set) var items: [LineSpan] = []

  init(limit: Int) {
    self.limit = limit
  }

  mutating func emit(
    _ line: Int, style: Int? = nil, otherNumber: Int? = nil, override: Int? = nil,
    gutter: StageGutterAttrs = StageGutterAttrs()
  ) {
    guard line < limit else { return }
    let span = LineSpan(
      line: line, style: style, otherNumber: otherNumber, override: override,
      gutterFill: gutter.fill, gutterButtons: gutter.buttons,
      numberSelectGroup: gutter.selectGroup)
    if let last = items.last {
      if last.line == line {
        items[items.count - 1] = span
        return
      }
      if otherNumber == nil, last.otherNumber == nil, gutter.buttons == nil,
        last.style == style, last.override == override, last.gutterFill == gutter.fill,
        last.numberSelectGroup == gutter.selectGroup
      {
        return
      }
    }
    items.append(span)
  }
}

/// 境昇順に差し込み行・帯を積むビルダー。
struct StageInsertionWriter {
  private var items: [RowInsertion] = []
  private var pendingBoundary: Int?
  private var pendingLines: [InsertedLine] = []

  mutating func appendLines(at boundary: Int, _ lines: [InsertedLine]) {
    guard !lines.isEmpty else { return }
    if pendingBoundary != boundary { flush() }
    pendingBoundary = boundary
    pendingLines.append(contentsOf: lines)
  }

  mutating func appendLine(at boundary: Int, _ line: InsertedLine) {
    if pendingBoundary != boundary { flush() }
    pendingBoundary = boundary
    pendingLines.append(line)
  }

  mutating func appendBand(at boundary: Int, _ band: Int) {
    flush()
    items.append(RowInsertion(line: boundary, content: .rowBand(band)))
  }

  mutating func finish() -> [RowInsertion] {
    flush()
    return items
  }

  private mutating func flush() {
    guard let boundary = pendingBoundary else { return }
    items.append(RowInsertion(line: boundary, content: .lines(pendingLines)))
    pendingBoundary = nil
    pendingLines = []
  }
}

/// 並列片側のビルダー。
struct StageSideWriter {
  var insertions = StageInsertionWriter()
  var spans: StageSpanWriter

  init(limit: Int) {
    spans = StageSpanWriter(limit: limit)
  }
}
