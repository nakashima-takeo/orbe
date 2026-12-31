import AppKit
import SwiftUI

@MainActor
@Observable
final class HarnessTableHoverState {
  struct Cell: Hashable {
    let row: Int
    let column: Int
  }

  private(set) var hoveredRow: Int?
  @ObservationIgnored private var hoveredCells: Set<Cell> = []
  @ObservationIgnored private var lastEnteredRow: Int?

  func setHovering(_ hovering: Bool, row: Int, column: Int) {
    let cell = Cell(row: row, column: column)
    if hovering {
      hoveredCells.insert(cell)
      lastEnteredRow = row
    } else {
      hoveredCells.remove(cell)
    }
    updateHoveredRow()
  }

  func clear() {
    hoveredCells.removeAll()
    lastEnteredRow = nil
    if hoveredRow != nil {
      hoveredRow = nil
    }
  }

  private func updateHoveredRow() {
    let nextRow: Int?
    if let lastEnteredRow, hoveredCells.contains(where: { $0.row == lastEnteredRow }) {
      nextRow = lastEnteredRow
    } else {
      nextRow = hoveredCells.map(\.row).min()
    }
    if hoveredRow != nextRow {
      hoveredRow = nextRow
    }
  }
}

struct HarnessMarkdownTableLayout: Layout {
  let columnCount: Int
  let bodyRowCount: Int
  let availableWidth: CGFloat
  let textMetrics: HarnessTextMetrics

  struct Metrics {
    var columnWidths: [CGFloat]
    var rowHeights: [CGFloat]
    var totalWidth: CGFloat
    var totalHeight: CGFloat
  }

  static func computeColumnWidths(
    headerNaturals: [CGFloat],
    columnNaturals: [CGFloat],
    availableWidth: CGFloat,
    textMetrics: HarnessTextMetrics
  ) -> [CGFloat] {
    let count = columnNaturals.count
    guard count > 0 else { return [] }
    let targetWidth = max(1, availableWidth)
    let naturals = columnNaturals.map { max(1, $0) }
    let headerCapWidth = textMetrics.length(Theme.Layout.harnessMdTableHeaderCapWidth)
    let colMinFloor = textMetrics.length(Theme.Layout.harnessMdTableColMinFloor)
    let floors: [CGFloat] = (0..<count).map { col in
      let minFloor = max(min(headerNaturals[col], headerCapWidth), colMinFloor)
      return min(naturals[col], minFloor)
    }

    let naturalSum = naturals.reduce(0, +)
    if naturalSum <= targetWidth {
      let extra = targetWidth - naturalSum
      return naturals.map { width in
        width + extra * (width / naturalSum)
      }
    }

    let floorSum = floors.reduce(0, +)
    if floorSum <= targetWidth {
      var widths = floors
      var remaining = targetWidth - floorSum
      var unfilled = (0..<count).filter { naturals[$0] - widths[$0] > 0.001 }
      while !unfilled.isEmpty, remaining > 0.001 {
        unfilled.sort { (naturals[$0] - widths[$0]) < (naturals[$1] - widths[$1]) }
        let share = remaining / CGFloat(unfilled.count)
        let smallestIdx = unfilled[0]
        let smallestDeficit = naturals[smallestIdx] - widths[smallestIdx]
        if smallestDeficit <= share {
          widths[smallestIdx] = naturals[smallestIdx]
          remaining -= smallestDeficit
          unfilled.removeFirst()
        } else {
          for col in unfilled {
            widths[col] += share
          }
          remaining = 0
        }
      }
      return widths
    }

    let scrollColMax = textMetrics.length(Theme.Layout.harnessMdTableScrollColMax)
    return naturals.map { min($0, scrollColMax) }
  }

  func makeCache(subviews: Subviews) -> Metrics {
    Metrics(columnWidths: [], rowHeights: [], totalWidth: 0, totalHeight: 0)
  }

  func sizeThatFits(
    proposal: ProposedViewSize, subviews: Subviews, cache: inout Metrics
  ) -> CGSize {
    cache = measure(subviews: subviews)
    return CGSize(width: cache.totalWidth, height: cache.totalHeight)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Metrics
  ) {
    if cache.columnWidths.count != columnCount || cache.rowHeights.count != bodyRowCount + 1 {
      cache = measure(subviews: subviews)
    }
    let totalRows = 1 + bodyRowCount
    guard columnCount > 0, subviews.count >= totalRows + totalRows * columnCount else { return }

    var y = bounds.minY
    for row in 0..<totalRows {
      let height = cache.rowHeights[row]
      subviews[row].place(
        at: CGPoint(x: bounds.minX, y: y),
        proposal: ProposedViewSize(width: cache.totalWidth, height: height)
      )
      y += height
    }

    let cellBase = totalRows
    y = bounds.minY
    for row in 0..<totalRows {
      let height = cache.rowHeights[row]
      var x = bounds.minX
      for col in 0..<columnCount {
        let width = cache.columnWidths[col]
        let idx = cellBase + row * columnCount + col
        subviews[idx].place(
          at: CGPoint(x: x, y: y),
          proposal: ProposedViewSize(width: width, height: height)
        )
        x += width
      }
      y += height
    }
  }

  private func measure(subviews: Subviews) -> Metrics {
    let totalRows = 1 + bodyRowCount
    guard columnCount > 0, subviews.count >= totalRows + totalRows * columnCount else {
      return Metrics(columnWidths: [], rowHeights: [], totalWidth: 0, totalHeight: 0)
    }
    let cellBase = totalRows
    var headerNaturals = Array(repeating: CGFloat(0), count: columnCount)
    var columnNaturals = Array(repeating: CGFloat(0), count: columnCount)
    for row in 0..<totalRows {
      for col in 0..<columnCount {
        let idx = cellBase + row * columnCount + col
        let ideal = subviews[idx].sizeThatFits(.unspecified).width
        if row == 0 { headerNaturals[col] = ideal }
        columnNaturals[col] = max(columnNaturals[col], ideal)
      }
    }
    let widths = Self.computeColumnWidths(
      headerNaturals: headerNaturals,
      columnNaturals: columnNaturals,
      availableWidth: availableWidth,
      textMetrics: textMetrics
    )
    var rowHeights = Array(repeating: CGFloat(0), count: totalRows)
    for row in 0..<totalRows {
      var maxHeight: CGFloat = 0
      for col in 0..<columnCount {
        let idx = cellBase + row * columnCount + col
        let size = subviews[idx].sizeThatFits(ProposedViewSize(width: widths[col], height: nil))
        maxHeight = max(maxHeight, size.height)
      }
      rowHeights[row] = maxHeight
    }
    return Metrics(
      columnWidths: widths,
      rowHeights: rowHeights,
      totalWidth: widths.reduce(0, +),
      totalHeight: rowHeights.reduce(0, +)
    )
  }
}

struct HarnessMarkdownTableView: View {
  let table: HarnessMarkdownTable
  var baseTextColor: NSColor = Theme.Color.textPrimary
  var caret: HarnessStreamingCaret?

  @Environment(\.harnessTextMetrics) private var textMetrics
  @State private var viewportWidth: CGFloat = 0
  @State private var hoverState = HarnessTableHoverState()

  private var effectiveViewportWidth: CGFloat {
    viewportWidth > 0 ? viewportWidth : Theme.Layout.harnessMdFallbackViewportWidth
  }

  private var caretCell: (row: Int, col: Int)? {
    guard caret != nil, table.columnCount > 0 else { return nil }
    if let lastRow = table.rows.last {
      let rowIndex = table.rows.count
      let col = lastRow.lastIndex(where: { !$0.isEmpty }) ?? (table.columnCount - 1)
      return (row: rowIndex, col: col)
    }
    let col = table.headers.lastIndex(where: { !$0.isEmpty }) ?? (table.columnCount - 1)
    return (row: 0, col: col)
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Layout.harnessMdTableRadius)
    let targetCaretCell = caretCell
    let rows = Array(table.rows.enumerated())
    let headers = zip(table.headers, table.alignments)
    ScrollView(.horizontal) {
      HarnessMarkdownTableLayout(
        columnCount: table.columnCount,
        bodyRowCount: table.rows.count,
        availableWidth: effectiveViewportWidth,
        textMetrics: textMetrics
      ) {
        headerRowBackground
        ForEach(rows, id: \.offset) { rowIndex, _ in
          HarnessTableRowBackgroundView(
            rowIndex: rowIndex,
            isLastRow: rowIndex == table.rows.count - 1,
            hoverState: hoverState
          )
        }
        ForEach(Array(headers.enumerated()), id: \.offset) { col, header in
          headerCellView(
            runs: header.0,
            alignment: header.1,
            caret: targetCaretCell?.row == 0 && targetCaretCell?.col == col ? caret : nil
          )
          .harnessSearchPart(.cell(row: 0, column: col))
        }
        ForEach(rows, id: \.offset) { rowIndex, row in
          let cells = zip(row, table.alignments)
          ForEach(Array(cells.enumerated()), id: \.offset) { col, cell in
            bodyCellView(
              runs: cell.0,
              alignment: cell.1,
              rowIndex: rowIndex,
              columnIndex: col,
              caret: targetCaretCell?.row == rowIndex + 1 && targetCaretCell?.col == col
                ? caret : nil
            )
            .harnessSearchPart(.cell(row: rowIndex + 1, column: col))
          }
        }
      }
    }
    .scrollIndicators(.automatic)
    .onGeometryChange(for: CGFloat.self) {
      $0.size.width
    } action: {
      viewportWidth = $0
    }
    .background(Color.theme.surface0)
    .clipShape(shape)
    .overlay {
      shape.strokeBorder(Color.theme.surface1, lineWidth: Theme.Stroke.hairline)
    }
    .onDisappear {
      hoverState.clear()
    }
  }

  private var headerRowBackground: some View {
    Color.theme.harnessMdTableHeadBg
      .overlay(alignment: .bottom) {
        Rectangle()
          .fill(Color.theme.surface2)
          .frame(height: Theme.Stroke.hairline)
      }
  }

  private func headerCellView(
    runs: [HarnessMarkdownInlineRun],
    alignment: MarkdownTableAlignment,
    caret: HarnessStreamingCaret?
  ) -> some View {
    ZStack(alignment: frameAlignment(for: alignment)) {
      HarnessMarkdownInlineTextView(
        runs: runs,
        baseFont: textMetrics.nsFont(Theme.Typography.harnessMdTableHeader),
        lineHeight: Theme.Typography.harnessMdTableLineHeight,
        baseColor: baseTextColor,
        alignment: textAlignment(for: alignment),
        usesMonospacedDigits: alignment == .trailing,
        caret: caret
      )
    }
    .padding(.horizontal, Theme.Layout.harnessMdTableCellPadX)
    .padding(.vertical, Theme.Layout.harnessMdTableCellPadY)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: frameAlignment(for: alignment))
  }

  private func bodyCellView(
    runs: [HarnessMarkdownInlineRun],
    alignment: MarkdownTableAlignment,
    rowIndex: Int,
    columnIndex: Int,
    caret: HarnessStreamingCaret?
  ) -> some View {
    ZStack(alignment: frameAlignment(for: alignment)) {
      HarnessMarkdownInlineTextView(
        runs: runs,
        baseFont: textMetrics.nsFont(Theme.Typography.harnessMdTable),
        lineHeight: Theme.Typography.harnessMdTableLineHeight,
        baseColor: baseTextColor,
        alignment: textAlignment(for: alignment),
        usesMonospacedDigits: alignment == .trailing,
        caret: caret
      )
    }
    .padding(.horizontal, Theme.Layout.harnessMdTableCellPadX)
    .padding(.vertical, Theme.Layout.harnessMdTableCellPadY)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: frameAlignment(for: alignment))
    .contentShape(Rectangle())
    .onHover { hovering in
      hoverState.setHovering(hovering, row: rowIndex, column: columnIndex)
    }
    .onDisappear {
      hoverState.setHovering(false, row: rowIndex, column: columnIndex)
    }
  }

  private func frameAlignment(for alignment: MarkdownTableAlignment) -> Alignment {
    switch alignment {
    case .leading: .topLeading
    case .center: .top
    case .trailing: .topTrailing
    }
  }

  private func textAlignment(for alignment: MarkdownTableAlignment) -> TextAlignment {
    switch alignment {
    case .leading: .leading
    case .center: .center
    case .trailing: .trailing
    }
  }
}

private struct HarnessTableRowBackgroundView: View {
  let rowIndex: Int
  let isLastRow: Bool
  let hoverState: HarnessTableHoverState

  var body: some View {
    let isHovered = hoverState.hoveredRow == rowIndex
    Rectangle()
      .fill(isHovered ? Color.theme.harnessMdTableRowHover : .clear)
      .overlay(alignment: .bottom) {
        if !isLastRow {
          Rectangle()
            .fill(Color.theme.surface1)
            .frame(height: Theme.Stroke.hairline)
        }
      }
      .allowsHitTesting(false)
  }
}
