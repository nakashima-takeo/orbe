import Foundation
import cmark_gfm
import cmark_gfm_extensions

extension MarkdownParser {
  struct TableBuilder<Link: Sendable & Equatable> {
    let alignments: [MarkdownTableAlignment]
    var headers: [[MarkdownInlineRun<Link>]] = []
    var rows: [[[MarkdownInlineRun<Link>]]] = []
    var currentRow: [[MarkdownInlineRun<Link>]] = []
    var currentRowIsHeader = false
    var isOverflowed = false

    static func overflowed() -> TableBuilder<Link> {
      var builder = TableBuilder<Link>(alignments: [])
      builder.isOverflowed = true
      return builder
    }

    mutating func appendCell(_ runs: [MarkdownInlineRun<Link>]) {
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
      if (1 + rows.count) * alignments.count > MarkdownParser.maxTableCells {
        markOverflowed()
      }
    }

    private mutating func markOverflowed() {
      isOverflowed = true
      headers.removeAll(keepingCapacity: false)
      rows.removeAll(keepingCapacity: false)
      currentRow.removeAll(keepingCapacity: false)
    }

    func build() -> MarkdownTable<Link>? {
      guard !isOverflowed else { return nil }
      let columnCount = alignments.count
      guard columnCount > 0 else { return nil }
      let normalizedAlignments =
        alignments.count >= columnCount
        ? Array(alignments.prefix(columnCount))
        : alignments + Array(repeating: .leading, count: columnCount - alignments.count)
      let padRow: ([[MarkdownInlineRun<Link>]]) -> [[MarkdownInlineRun<Link>]] = { row in
        row.count >= columnCount
          ? Array(row.prefix(columnCount))
          : row + Array(repeating: [], count: columnCount - row.count)
      }
      return MarkdownTable(
        alignments: normalizedAlignments, headers: padRow(headers), rows: rows.map(padRow))
    }
  }
}

extension MarkdownParser.Converter {
  mutating func enterTable(_ node: MarkdownParser.Node) {
    let columns = Int(cmark_gfm_extensions_get_table_columns(node))
    if columns > MarkdownParser.maxTableColumns {
      table = MarkdownParser.TableBuilder<Resolver.Link>.overflowed()
      return
    }
    let ptr = cmark_gfm_extensions_get_table_alignments(node)
    let alignments: [MarkdownTableAlignment] = (0..<columns).map { col in
      switch ptr?[col] ?? 0 {
      case UInt8(ascii: "c"): .center
      case UInt8(ascii: "r"): .trailing
      default: .leading
      }
    }
    table = MarkdownParser.TableBuilder<Resolver.Link>(alignments: alignments)
  }

  mutating func enterTableRow(_ node: MarkdownParser.Node) {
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

  mutating func exitTable(_ node: MarkdownParser.Node) {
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
