import AppKit
import SwiftUI

/// 表本体の再評価を避けるため、本体行のホバー状態だけを行背景ビュー末端へ購読させる独立モデル。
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

/// 日本語最小許容幅・water-filling 配分・多列横スクロールを担うネイティブ表 `Layout`。
/// 各セルはちょうど 1 サブビューであることを前提に添字で引く。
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

  /// 各列の自然幅・ヘッダー自然幅と利用可能幅から確定列幅を解く純関数。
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
      // ① 自然幅の和が収まる: 余剰幅を比例配分して全幅へ広げる。
      let extra = targetWidth - naturalSum
      return naturals.map { width in
        width + extra * (width / naturalSum)
      }
    }

    let floorSum = floors.reduce(0, +)
    if floorSum <= targetWidth {
      // ② 最小許容幅の和が収まる: 短い列から順に自然幅を満たす water-filling 配分。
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

    // ③ 最小許容幅の和が溢れる多列: 各列を上限幅で切り、横スクロールへ回す。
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

    // 1. 行背景（ヘッダー 1 + 本体行）を各行の確定高さ・表全幅でセル背面へ配置する。
    var y = bounds.minY
    for row in 0..<totalRows {
      let height = cache.rowHeights[row]
      subviews[row].place(
        at: CGPoint(x: bounds.minX, y: y),
        proposal: ProposedViewSize(width: cache.totalWidth, height: height)
      )
      y += height
    }

    // 2. セルを確定列幅・確定行高で前面へ配置する。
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

/// ハーネス Assistant 本文のネイティブ GFM 表ビュー。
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

  /// 生成中キャレットの伝播先（最終行の最終非空セル、全空なら最終列セル）。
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
    ScrollView(.horizontal) {
      HarnessMarkdownTableLayout(
        columnCount: table.columnCount,
        bodyRowCount: table.rows.count,
        availableWidth: effectiveViewportWidth,
        textMetrics: textMetrics
      ) {
        // 行背景（ヘッダー + 本体行）
        headerRowBackground
        ForEach(table.rows.indices, id: \.self) { rowIndex in
          HarnessTableRowBackgroundView(
            rowIndex: rowIndex,
            isLastRow: rowIndex == table.rows.count - 1,
            hoverState: hoverState
          )
        }
        // ヘッダーセル
        ForEach(0..<table.columnCount, id: \.self) { col in
          headerCellView(
            runs: table.headers[col],
            alignment: table.alignments[col],
            caret: targetCaretCell?.row == 0 && targetCaretCell?.col == col ? caret : nil
          )
          .harnessSearchPart(.cell(row: 0, column: col))
        }
        // 本体セル
        ForEach(table.rows.indices, id: \.self) { rowIndex in
          ForEach(0..<table.columnCount, id: \.self) { col in
            bodyCellView(
              runs: table.rows[rowIndex][col],
              alignment: table.alignments[col],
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
    alignment: HarnessMarkdownTableAlignment,
    caret: HarnessStreamingCaret?
  ) -> some View {
    // 空セルでも HarnessMarkdownTableLayout へ 1 サブビューを渡すため包む。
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
    alignment: HarnessMarkdownTableAlignment,
    rowIndex: Int,
    columnIndex: Int,
    caret: HarnessStreamingCaret?
  ) -> some View {
    // 空セルでも HarnessMarkdownTableLayout へ 1 サブビューを渡すため包む。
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

  private func frameAlignment(for alignment: HarnessMarkdownTableAlignment) -> Alignment {
    switch alignment {
    case .leading: .topLeading
    case .center: .top
    case .trailing: .topTrailing
    }
  }

  private func textAlignment(for alignment: HarnessMarkdownTableAlignment) -> TextAlignment {
    switch alignment {
    case .leading: .leading
    case .center: .center
    case .trailing: .trailing
    }
  }
}

/// 本体行の背景と下端罫線。`HarnessTableHoverState` をこの末端ビューだけが購読する。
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
