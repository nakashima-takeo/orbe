import Foundation
import cmark_gfm
import cmark_gfm_extensions

/// ハーネス Markdown 変換器の GFM 表構築と列数・セル総数上限による原文フォールバック。
extension HarnessMarkdown {
  struct TableBuilder {
    let alignments: [HarnessMarkdownTableAlignment]
    var headers: [[HarnessMarkdownInlineRun]] = []
    var rows: [[[HarnessMarkdownInlineRun]]] = []
    var currentRow: [[HarnessMarkdownInlineRun]] = []
    var currentRowIsHeader = false
    var isOverflowed = false

    static func overflowed() -> TableBuilder {
      var builder = TableBuilder(alignments: [])
      builder.isOverflowed = true
      return builder
    }

    mutating func appendCell(_ runs: [HarnessMarkdownInlineRun]) {
      guard !isOverflowed else { return }
      currentRow.append(runs)
    }

    mutating func finishRow() {
      guard !isOverflowed else {
        currentRow = []
        return
      }
      if currentRowIsHeader {
        headers = currentRow
      } else {
        rows.append(currentRow)
      }
      currentRow = []
      if (1 + rows.count) * alignments.count > HarnessMarkdown.maxTableCells {
        markOverflowed()
      }
    }

    private mutating func markOverflowed() {
      isOverflowed = true
      headers.removeAll(keepingCapacity: false)
      rows.removeAll(keepingCapacity: false)
      currentRow.removeAll(keepingCapacity: false)
    }

    func build() -> HarnessMarkdownTable? {
      guard !isOverflowed else { return nil }
      let columnCount = alignments.count
      guard columnCount > 0 else { return nil }
      let normalizedAlignments =
        alignments.count >= columnCount
        ? Array(alignments.prefix(columnCount))
        : alignments + Array(repeating: .leading, count: columnCount - alignments.count)
      let padRow: ([[HarnessMarkdownInlineRun]]) -> [[HarnessMarkdownInlineRun]] = { row in
        row.count >= columnCount
          ? Array(row.prefix(columnCount))
          : row + Array(repeating: [], count: columnCount - row.count)
      }
      return HarnessMarkdownTable(
        alignments: normalizedAlignments, headers: padRow(headers), rows: rows.map(padRow))
    }
  }
}

extension HarnessMarkdown.Converter {
  mutating func enterTable(_ node: HarnessMarkdown.Node) {
    let columns = Int(cmark_gfm_extensions_get_table_columns(node))
    if columns > HarnessMarkdown.maxTableColumns {
      table = HarnessMarkdown.TableBuilder.overflowed()
      return
    }
    let ptr = cmark_gfm_extensions_get_table_alignments(node)
    let alignments: [HarnessMarkdownTableAlignment] = (0..<columns).map { col in
      switch ptr?[col] ?? 0 {
      case UInt8(ascii: "c"): .center
      case UInt8(ascii: "r"): .trailing
      default: .leading
      }
    }
    table = HarnessMarkdown.TableBuilder(alignments: alignments)
  }

  mutating func enterTableRow(_ node: HarnessMarkdown.Node) {
    guard table?.isOverflowed != true else { return }
    table?.currentRow = []
    table?.currentRowIsHeader = cmark_gfm_extensions_get_table_row_is_header(node) != 0
  }

  mutating func enterTableCell() {
    guard table?.isOverflowed != true else { return }
    beginInlineCollection()
  }

  mutating func exitTableCell() {
    guard table?.isOverflowed != true else { return }
    let runs = finishInlineCollection()
    table?.appendCell(runs)
  }

  mutating func exitTableRow() {
    table?.finishRow()
  }

  mutating func exitTable(_ node: HarnessMarkdown.Node) {
    if let builder = table {
      if builder.isOverflowed {
        let raw = ensureSourceIndex().writtenText(of: node)
        if !raw.isEmpty {
          appendBlock(.codeBlock(language: nil, code: raw))
        }
      } else if let built = builder.build() {
        appendBlock(.table(built))
      }
    }
    table = nil
  }
}
