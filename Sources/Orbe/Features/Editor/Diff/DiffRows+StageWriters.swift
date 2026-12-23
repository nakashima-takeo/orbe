import Foundation
import OrbeEditorCore

/// `DiffRows` のステージ付き並び・3 層並びが共有する内部補助型群。
extension DiffRows {
  /// ハンク 1 つの行スタイル 4 種（追加・削除・1 行にまとめた書き換え・詰め物）。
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

  /// ハンク 1 つ（かその一部）の表示行範囲と版行範囲の対応。`lines` は、区分の版行番号での行の対応。
  struct StageHunkMap {
    let bucket: DiffStageBucket
    let valid: DiffStage.ValidLines
    let lines: LineCorrespondence
    let oldDisplay: Range<Int>
    let newDisplay: Range<Int>
    let oldModel: Range<Int>
    let newModel: Range<Int>

    init(
      bucket: DiffStageBucket, valid: DiffStage.ValidLines, lines: LineCorrespondence,
      oldDisplay: Range<Int>, newDisplay: Range<Int>,
      model: (old: Range<Int>, new: Range<Int>)? = nil
    ) {
      self.bucket = bucket
      self.valid = valid
      self.lines = lines
      self.oldDisplay = oldDisplay
      self.newDisplay = newDisplay
      self.oldModel = model?.old ?? oldDisplay
      self.newModel = model?.new ?? newDisplay
    }

    /// ハンクの中の行のまとまり（版行番号）。
    var blocks: [LineCorrespondence.Block] {
      lines.blocks(in: LineHunk(old: oldModel, new: newModel))
    }

    /// ハンクのうち、版行範囲 `old`・`new` の部分。
    func part(old: Range<Int>, new: Range<Int>) -> StageHunkMap {
      let display = { (lines: Range<Int>, model: Range<Int>, display: Range<Int>) in
        let start = display.lowerBound + lines.lowerBound - model.lowerBound
        return start..<(start + lines.count)
      }
      return StageHunkMap(
        bucket: bucket, valid: valid, lines: lines,
        oldDisplay: display(old, oldModel, oldDisplay),
        newDisplay: display(new, newModel, newDisplay), model: (old, new))
    }
  }

  /// 1 行分のガター・番号選択属性の束。
  struct GutterAttrs {
    var fill: Int?
    var buttons: GutterButtons?
    var selectGroup: Int?
  }

  /// ハンク 1 件の有効範囲とボタン配置済み状態。
  struct StageHunkState {
    let validOld: Range<Int>
    let validNew: Range<Int>
    /// 有効範囲の行の数（両側とも入る対は 1 行）。
    let lineCount: Int
    let intersects: Bool
    var placedNormalButton = false

    var hasValidLines: Bool { !validOld.isEmpty || !validNew.isEmpty }
  }

  /// インライン 1 行の選択上書き・ガター属性。
  struct StageInlineRow {
    let override: Int?
    let gutter: GutterAttrs
  }

  /// 並列 1 段の左右上書き・選択グループ・中央ガター属性。
  struct StageSideRow {
    let leftOverride: Int?
    let leftSelectGroup: Int?
    let rightOverride: Int?
    let rightSelectGroup: Int?
    let gutterFill: Int?
    let gutterButtons: GutterButtons?
  }

  /// 文書行の区間ビルダー。直前区間と属性が一致しボタン無しの行は区間を増やさずに引き継ぐ。
  struct SpanWriter {
    let limit: Int
    private(set) var items: [LineSpan] = []

    init(limit: Int) {
      self.limit = limit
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

  /// 境昇順に差し込み行・帯を積むビルダー。同じ境に連続する `.lines` だけ 1 ブロックへまとめる。
  struct InsertionWriter {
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

  /// 並列片側のビルダー。
  struct SideWriter {
    var insertions = InsertionWriter()
    var spans: SpanWriter

    init(limit: Int) {
      spans = SpanWriter(limit: limit)
    }
  }
}
