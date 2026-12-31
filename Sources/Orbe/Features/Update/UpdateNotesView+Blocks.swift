import SwiftUI

struct UpdateNotesCodeBlockView: View {
  let language: String?
  let code: String
  let availableWidth: CGFloat

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Radius.row)
    VStack(alignment: .leading, spacing: 0) {
      if let language {
        Text(verbatim: language)
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.tail)
          .padding(.horizontal, Theme.Space.step + 2)
          .padding(.vertical, Theme.Space.tick + 1)
          .frame(maxWidth: .infinity, alignment: .leading)
          .overlay(alignment: .bottom) {
            Rectangle().fill(Color.theme.surface1).frame(height: Theme.Stroke.hairline)
          }
      }
      ScrollView(.horizontal) {
        Text(verbatim: code.isEmpty ? " " : code)
          .font(Font.theme.codeSmall)
          .foregroundStyle(Color.theme.textPrimary)
          .lineSpacing(Theme.Space.hair + 1)
          .fixedSize(horizontal: true, vertical: true)
          .padding(.horizontal, Theme.Space.step + 2)
          .padding(.vertical, Theme.Space.step)
          .frame(minWidth: availableWidth, alignment: .leading)
      }
      .scrollIndicators(.automatic)
    }
    .background(Color.theme.bgSunken)
    .clipShape(shape)
    .overlay {
      shape.strokeBorder(Color.theme.surface1, lineWidth: Theme.Stroke.hairline)
    }
  }
}

struct UpdateNotesBlockQuoteView: View {
  let blocks: [MarkdownBlock<URL>]
  let availableWidth: CGFloat

  private static let padLeading = Theme.Stroke.focusRing + Theme.Space.step
  private static let padTrailing = Theme.Space.step

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Radius.sm)
    let innerWidth = max(1, availableWidth - Self.padLeading - Self.padTrailing)
    UpdateNotesBlockListView(
      blocks: blocks,
      category: .neutral,
      availableWidth: innerWidth,
      listDepth: 0,
      unclassifiedBulletDepth: 0,
      inBlockQuote: true,
      blockSpacing: Theme.Space.note
    )
    .padding(.vertical, Theme.Space.note)
    .padding(.leading, Self.padLeading)
    .padding(.trailing, Self.padTrailing)
    .background(shape.fill(Color.theme.bgSunken))
    .overlay(alignment: .leading) {
      Rectangle()
        .fill(Color.theme.textMuted.opacity(Theme.Opacity.dormant))
        .frame(width: Theme.Stroke.focusRing)
    }
    .clipShape(shape)
  }
}

struct UpdateNotesTableView: View {
  let table: MarkdownTable<URL>
  let availableWidth: CGFloat

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Radius.row)
    let rows = Array(table.rows.enumerated())
    let headers = zip(table.headers, table.alignments)
    ScrollView(.horizontal) {
      UpdateNotesTableLayout(
        columnCount: table.columnCount,
        bodyRowCount: table.rows.count,
        availableWidth: availableWidth
      ) {
        headerRowBackground
        ForEach(rows, id: \.offset) { rowIndex, _ in
          bodyRowBackground(isLast: rowIndex == table.rows.count - 1)
        }
        ForEach(Array(headers.enumerated()), id: \.offset) { _, header in
          cellView(runs: header.0, alignment: header.1, isHeader: true)
        }
        ForEach(rows, id: \.offset) { _, row in
          let cells = zip(row, table.alignments)
          ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
            cellView(runs: cell.0, alignment: cell.1, isHeader: false)
          }
        }
      }
    }
    .scrollIndicators(.automatic)
    .background(Color.theme.surface0)
    .clipShape(shape)
    .overlay {
      shape.strokeBorder(Color.theme.surface1, lineWidth: Theme.Stroke.hairline)
    }
    .modifier(UpdateNotesLinks())
  }

  private var headerRowBackground: some View {
    Color.theme.bgSunken
      .overlay(alignment: .bottom) {
        Rectangle().fill(Color.theme.surface1).frame(height: Theme.Stroke.hairline)
      }
      .allowsHitTesting(false)
  }

  private func bodyRowBackground(isLast: Bool) -> some View {
    Color.clear
      .overlay(alignment: .bottom) {
        if !isLast {
          Rectangle().fill(Color.theme.surface1).frame(height: Theme.Stroke.hairline)
        }
      }
      .allowsHitTesting(false)
  }

  private func cellView(
    runs: [MarkdownInlineRun<URL>], alignment: MarkdownTableAlignment, isHeader: Bool
  ) -> some View {
    let baseFont = isHeader ? Font.theme.body.weight(.semibold) : Font.theme.body
    let codeFont = isHeader ? Font.theme.code.weight(.semibold) : Font.theme.code
    let text = Text(UpdateNotes.attributed(of: runs, codeFont: codeFont))
      .font(alignment == .trailing ? baseFont.monospacedDigit() : baseFont)
      .foregroundStyle(isHeader ? Color.theme.textPrimary : Color.theme.textSecondary)
      .multilineTextAlignment(textAlignment(for: alignment))
      .fixedSize(horizontal: false, vertical: true)
    return
      text
      .padding(.horizontal, Theme.Space.step)
      .padding(.vertical, Theme.Space.note)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: frameAlignment(for: alignment))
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

private struct UpdateNotesTableLayout: Layout {
  private static let colMinFloor: CGFloat = 64
  private static let headerCapWidth: CGFloat = 120
  private static let scrollColMax: CGFloat = 200

  let columnCount: Int
  let bodyRowCount: Int
  let availableWidth: CGFloat

  struct Metrics {
    var columnWidths: [CGFloat]
    var rowHeights: [CGFloat]
    var totalWidth: CGFloat
    var totalHeight: CGFloat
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
        proposal: ProposedViewSize(width: cache.totalWidth, height: height))
      y += height
    }

    let cellBase = totalRows
    y = bounds.minY
    for row in 0..<totalRows {
      let height = cache.rowHeights[row]
      var x = bounds.minX
      for col in 0..<columnCount {
        let width = cache.columnWidths[col]
        subviews[cellBase + row * columnCount + col].place(
          at: CGPoint(x: x, y: y),
          proposal: ProposedViewSize(width: width, height: height))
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
        let ideal = subviews[cellBase + row * columnCount + col].sizeThatFits(.unspecified).width
        if row == 0 { headerNaturals[col] = ideal }
        columnNaturals[col] = max(columnNaturals[col], ideal)
      }
    }
    let widths = Self.computeColumnWidths(
      headerNaturals: headerNaturals,
      columnNaturals: columnNaturals,
      availableWidth: availableWidth)
    var rowHeights = Array(repeating: CGFloat(0), count: totalRows)
    for row in 0..<totalRows {
      var maxHeight: CGFloat = 0
      for col in 0..<columnCount {
        let size = subviews[cellBase + row * columnCount + col].sizeThatFits(
          ProposedViewSize(width: widths[col], height: nil))
        maxHeight = max(maxHeight, size.height)
      }
      rowHeights[row] = maxHeight
    }
    return Metrics(
      columnWidths: widths,
      rowHeights: rowHeights,
      totalWidth: widths.reduce(0, +),
      totalHeight: rowHeights.reduce(0, +))
  }

  private static func computeColumnWidths(
    headerNaturals: [CGFloat],
    columnNaturals: [CGFloat],
    availableWidth: CGFloat
  ) -> [CGFloat] {
    let count = columnNaturals.count
    guard count > 0 else { return [] }
    let targetWidth = max(1, availableWidth)
    let naturals = columnNaturals.map { max(1, $0) }
    let floors: [CGFloat] = (0..<count).map { col in
      min(naturals[col], max(min(headerNaturals[col], headerCapWidth), colMinFloor))
    }
    let naturalSum = naturals.reduce(0, +)
    if naturalSum <= targetWidth {
      let extra = targetWidth - naturalSum
      return naturals.map { $0 + extra * ($0 / naturalSum) }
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
          for col in unfilled { widths[col] += share }
          remaining = 0
        }
      }
      return widths
    }
    return naturals.map { min($0, scrollColMax) }
  }
}
