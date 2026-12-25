import Foundation
import OrbeEditorCore

extension DiffRows {
  struct RowStyles {
    let added: Int
    let removed: Int
    let modified: Int
    let pad: Int

    static func forTwoWay(_ bucket: DiffStageBucket) -> RowStyles {
      bucket == .staged
        ? RowStyles(
          added: DiffStyle.stagedAdded, removed: DiffStyle.stagedRemoved,
          modified: DiffStyle.stagedModified, pad: DiffStyle.stagedPad)
        : RowStyles(
          added: DiffStyle.added, removed: DiffStyle.removed, modified: DiffStyle.modified,
          pad: DiffStyle.pad)
    }

    static let overlapUnstaged = RowStyles(
      added: DiffStyle.stepUnstagedAdded, removed: DiffStyle.stepUnstagedRemoved,
      modified: DiffStyle.stepUnstagedModified, pad: DiffStyle.stepUnstagedPad)
  }

  struct StageHunkMap {
    let bucket: DiffStageBucket
    let valid: DiffStage.ValidLines
    let blocks: LineCorrespondence.Blocks
    let oldDisplay: Range<Int>
    let newDisplay: Range<Int>
    let oldModel: Range<Int>
    let newModel: Range<Int>

    init(
      bucket: DiffStageBucket, valid: DiffStage.ValidLines, blocks: LineCorrespondence.Blocks,
      display: (old: Range<Int>, new: Range<Int>)? = nil
    ) {
      self.bucket = bucket
      self.valid = valid
      self.blocks = blocks
      oldModel = blocks.hunk.oldLines
      newModel = blocks.hunk.newLines
      oldDisplay = display?.old ?? oldModel
      newDisplay = display?.new ?? newModel
    }

    func oldDisplay(of line: Int) -> Int { oldDisplay.lowerBound + line - oldModel.lowerBound }

    func newDisplay(of line: Int) -> Int { newDisplay.lowerBound + line - newModel.lowerBound }
  }

  struct GutterAttrs {
    var fill: Int?
    var buttons: GutterButtons?
    var selectGroup: Int?
  }

  struct StageHunkState {
    let validOld: Range<Int>
    let validNew: Range<Int>
    let lineCount: Int
    let intersects: Bool
    var placedNormalButton = false

    var hasValidLines: Bool { !validOld.isEmpty || !validNew.isEmpty }
  }

  struct StageInlineRow {
    let override: Int?
    let gutter: GutterAttrs
  }

  struct StageSideRow {
    let leftOverride: Int?
    let leftSelectGroup: Int?
    let rightOverride: Int?
    let rightSelectGroup: Int?
    let gutterFill: Int?
    let gutterButtons: GutterButtons?
  }

  struct SpanWriter {
    let limit: Int
    private(set) var items: [LineSpan] = []

    init(limit: Int, hunks: Int) {
      self.limit = limit
      items.reserveCapacity(hunks * 2 + 1)
    }

    mutating func emit(
      _ line: Int, style: Int? = nil, otherNumber: Int? = nil, override: Int? = nil,
      gutter: GutterAttrs = GutterAttrs()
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
        if last.otherNumber.map({ $0 + line - last.line }) == otherNumber, gutter.buttons == nil,
          last.style == style, last.override == override, last.gutterFill == gutter.fill,
          last.numberSelectGroup == gutter.selectGroup
        {
          return
        }
      }
      items.append(span)
    }
  }

  struct InsertionWriter {
    private var items: [RowInsertion] = []
    private var pendingBoundary: Int?
    private var pendingLines: [InsertedLine] = []

    mutating func appendLines(at boundary: Int, _ lines: [InsertedLine]) {
      guard !lines.isEmpty else { return }
      if pendingBoundary != boundary { flush() }
      pendingBoundary = boundary
      if pendingLines.isEmpty { pendingLines = lines } else { pendingLines += lines }
    }

    mutating func appendLine(at boundary: Int, _ line: InsertedLine) {
      if pendingBoundary != boundary { flush() }
      pendingBoundary = boundary
      pendingLines.append(line)
    }

    mutating func appendPads(at boundary: Int, count: Int, style: Int, gutterFill: Int? = nil) {
      guard count > 0 else { return }
      if pendingBoundary != boundary { flush() }
      pendingBoundary = boundary
      pendingLines.append(
        contentsOf: repeatElement(
          InsertedLine(style: style, gutterFill: gutterFill), count: count))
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

  struct SideWriter {
    var insertions = InsertionWriter()
    var spans: SpanWriter

    init(limit: Int, hunks: Int) {
      spans = SpanWriter(limit: limit, hunks: hunks)
    }
  }
}
