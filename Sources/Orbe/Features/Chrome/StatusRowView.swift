import AppKit
import SwiftUI

enum Chrome {
  static let headerHeight: CGFloat = 28
  static let tabRowHeight: CGFloat = 28
  static let barHeight: CGFloat = headerHeight + tabRowHeight
  static let leftColumn: CGFloat = 80
  static let edgePad: CGFloat = 16
  static let headerTrailingPad: CGFloat = 6
  static let tabRowPadY: CGFloat = 3
  static let tabGap: CGFloat = 5
  static let tabRowPadX: CGFloat = tabGap
  static let tabHeight: CGFloat = tabRowHeight - tabRowPadY * 2
  static let tabMaxWidth: CGFloat = 140
  static let tabMinWidth: CGFloat = 40
  static let tabEditFloor: CGFloat = 120
}

extension View {
  func tabRowShell() -> some View {
    padding(.vertical, Chrome.tabRowPadY)
      .padding(.horizontal, Chrome.tabRowPadX)
      .frame(height: Chrome.tabRowHeight)
      .background(Color.theme.tabRowBg, ignoresSafeAreaEdges: [])
  }
}

struct StatusRowView: View {
  @Bindable var model: StatusRowModel
  @Environment(\.chromeTranslucency) private var translucency
  @Environment(\.agentIconResolver) private var iconResolver
  @Environment(\.localization) var l10n
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.windowIsMain) private var windowIsMain
  @Environment(\.tabAddMenuOpen) private var tabAddMenuOpen
  @Environment(\.chromeFontResolver) var fontResolver

  private static let rollupWidth: CGFloat = 148

  let dragActivation: CGFloat = 6

  @State var dragState = DragState()
  private var drag: DragSession? { dragState.session }

  var body: some View {
    ZStack(alignment: .topLeading) {
      WindowDragArea()
      VStack(spacing: 0) {
        topRow.frame(height: Chrome.headerHeight)
        bottomRow
      }
    }
    .background(translucency.additiveBase)
  }

  private var headerLayout: (leading: CGFloat, yShift: CGFloat) {
    switch model.trafficLights {
    case .absent:
      return (Chrome.edgePad, 0)
    case .over(let centerY):
      return (Chrome.leftColumn, min(max(centerY - Chrome.headerHeight / 2, -4), 4))
    }
  }

  private var headerLayoutAnimation: Animation? {
    guard !reduceMotion else { return nil }
    let (p1, p2) = Theme.Motion.easing
    return .timingCurve(p1.x, p1.y, p2.x, p2.y, duration: Theme.Motion.base)
  }

  private var topRow: some View {
    HStack(spacing: Theme.Space.beat) {
      fontResolver.text(model.workspace, base: Theme.Typography.chrome)
        .font(Font.theme.chrome)
        .foregroundStyle(windowIsMain ? Color.theme.textPrimary : Color.theme.textMuted)
        .lineLimit(1)
        .layoutPriority(1)
      if let buildId = model.buildId {
        Text(buildId)
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .layoutPriority(1)
      }
      if !model.location.isEmpty {
        TruncatingSlotLayout {
          model.location.map { part in
            fontResolver.text(part.text, base: Theme.Typography.meta)
              .foregroundStyle(locationColor(part.tone))
          }
          .reduce(Text(verbatim: ""), +)
          .lineLimit(1)
          .truncationMode(.head)
          Text("…/").fixedSize().hidden()
        }
        .font(Font.theme.meta)
        .clipped()
      }

      Spacer(minLength: Theme.Space.beat)

      if let mac = model.mac {
        MacBadge(name: mac, placement: .chrome(receded: !windowIsMain))
          .layoutPriority(1)
      }

      if !model.rollup.isEmpty {
        StatusRollupView(rollup: model.rollup, receded: !windowIsMain)
          .fixedSize()
          .contentShape(Rectangle())
          .onTapGesture { model.onAttentionTap() }
          .frame(minWidth: model.mac == nil ? nil : Self.rollupWidth, alignment: .trailing)
      }

      TopBarSettingsButton(
        tooltip: l10n.string(.chromeSettingsTooltip), windowIsMain: windowIsMain,
        onTap: model.onOpenSettings)
    }
    .padding(.leading, headerLayout.leading)
    .padding(.trailing, Chrome.headerTrailingPad)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .offset(y: headerLayout.yShift)
    .animation(headerLayoutAnimation, value: model.trafficLights.isOverChrome)
  }

  private func locationColor(_ tone: LocationPart.Tone) -> Color {
    switch (tone, windowIsMain) {
    case (.dim, true): Color.theme.textMuted
    case (.text, true): Color.theme.statusText
    case (.accent, true): Color.theme.accentBright
    case (.dim, false): Color.theme.textMutedInactive
    case (.text, false), (.accent, false): Color.theme.textMuted
    }
  }

  private var bottomRow: some View {
    HStack(spacing: Chrome.tabGap) {
      if let home = model.home {
        homeCell(home)
        Rectangle().fill(Color.theme.tabDivider).frame(width: Theme.Stroke.hairline)
      }
      tabStrip
    }
    .tabRowShell()
  }

  private func homeCell(_ name: String) -> some View {
    DSTabSegment {
      DSTab(
        title: name, active: model.selection == .home, mark: .home,
        padX: Theme.Layout.homeCellPadX, action: model.onSelectHome, receded: !windowIsMain
      )
      .frame(width: homeCellWidth(name))
    }
  }

  private struct PositionedCell {
    let cell: TabStrip.Cell
    let width: CGFloat
  }

  private struct RenderedSegment: Identifiable {
    let id: Int
    let segment: TabStrip.Segment
    let cells: [PositionedCell]
  }

  private var tabStrip: some View {
    GeometryReader { geo in
      let strip = model.strip
      let row = StatusTabLayout.Row(
        segments: strip.ranges, jobStart: strip.jobStart,
        plusSegment: strip.plusSegment(for: model.selection), worktreeWidth: worktreeButtonWidth(),
        available: geo.size.width)
      let widths = tabWidths(strip, in: row)
      let geometry = StatusTabLayout.geometry(widths: widths, in: row)
      let segments = strip.segments.enumerated().map { index, segment in
        RenderedSegment(
          id: index, segment: segment,
          cells: zip(segment.cells, widths[segment.range]).map(PositionedCell.init))
      }
      ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: Chrome.tabGap) {
            ForEach(segments.prefix(row.jobStart)) { segment in
              tabSegment(segment, geometry: geometry, hasPlus: segment.id == row.plusSegment)
            }
            StatusWorktreeButton(width: row.worktreeWidth, action: model.onOpenWorktreePalette)
              .frame(minWidth: row.worktreeWidth, maxWidth: .infinity, alignment: .leading)
            ForEach(segments.dropFirst(row.jobStart)) { segment in
              tabSegment(segment, geometry: geometry, hasPlus: false)
            }
          }
          .frame(width: geometry.width, alignment: .leading)
          .frame(height: Chrome.tabHeight)
          .overlay(alignment: .leading) {
            if let drag {
              Rectangle()
                .fill(Color.theme.accentBright)
                .frame(width: Self.caretWidth, height: Chrome.tabHeight)
                .offset(x: Self.insertionCaretX(drag))
                .allowsHitTesting(false)
            }
          }
        }
        .scrollClipDisabled()
        .clipShape(Rectangle().inset(by: -DSTabSegmentMetrics.frameOutset))
        .transformAnchorPreference(key: TabAddMenuAnchor.self, value: .bounds) {
          $0.viewport = $1
        }
        .onChange(of: model.selection) { _, new in
          if case .tab(let i) = new { proxy.scrollTo(i, anchor: .center) }
        }
        .onChange(of: model.editingIndex) { _, new in
          if let n = new { proxy.scrollTo(n, anchor: .center) }
        }
        .onChange(of: model.strip.dragStructure) { _, _ in
          dragState.discard()
          if case .tab(let i) = model.selection { proxy.scrollTo(i, anchor: .center) }
        }
        .onChange(of: row.plusSegment) { _, _ in dragState.discard() }
        .onChange(of: strip.tabIds) { _, ids in growArrival(in: ids) }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: Chrome.tabHeight)
  }

  private func tabSegment(
    _ rendered: RenderedSegment, geometry: StatusTabLayout.Geometry, hasPlus: Bool
  ) -> some View {
    let s = rendered.id
    let segment = rendered.segment
    let grabbed = drag.flatMap { $0.source == .segment(s) ? $0 : nil }
    return DSTabSegment(
      kind: segment.isGroup ? .group(colorIndex: segment.colorIndex) : .single
    ) {
      if segment.isGroup {
        DSSegmentBar(colorIndex: segment.colorIndex)
          .gesture(dragGesture(.segment(s), geometry: geometry))
      }
      ForEach(rendered.cells, id: \.cell.id) { positioned in
        let cell = positioned.cell
        tabCell(cell, in: segment, width: positioned.width)
          .gesture(
            dragGesture(segment.isGroup ? .tab(cell.index) : .segment(s), geometry: geometry),
            including: model.editingIndex == cell.index ? .subviews : .all)
      }
      if hasPlus {
        DSSegmentPlus(open: tabAddMenuOpen, action: model.onOpenTabAddMenu)
          .anchorPreference(key: TabAddMenuAnchor.self, value: .bounds) {
            TabAddMenuAnchor(plus: $0)
          }
      }
    }
    .offset(x: grabbed?.translation ?? 0)
    .zIndex(grabbed == nil ? 0 : 1)
    .opacity(grabbed == nil ? 1 : 0.85)
  }

  private func growArrival(in ids: [Int?]) {
    guard let arrival = model.arrival, arrival.progress == 0, ids.contains(arrival.tabId) else {
      return
    }
    let (p1, p2) = Theme.Motion.easing
    withAnimation(
      .timingCurve(p1.x, p1.y, p2.x, p2.y, duration: Theme.Motion.homeTabArrival)
    ) {
      model.arrival?.progress = 1
    }
  }

  private func tabCell(_ cell: TabStrip.Cell, in segment: TabStrip.Segment, width: CGFloat)
    -> some View
  {
    let i = cell.index
    let tabId = cell.tabId
    let isEditing = model.editingIndex == i
    let grabbed = drag.flatMap { $0.source == .tab(i) ? $0 : nil }
    let arrival = model.arrival.flatMap { $0.tabId == tabId ? $0 : nil }
    return DSTab(
      title: displayTitle(cell), active: model.selection == .tab(i), stateGlyph: cell.glyph,
      stateSymbol: cell.glyph.flatMap { iconResolver.symbol(for: $0) },
      trailingMark: trailingMark(of: cell, in: segment),
      trailingMarkLabel: cell.queuedInstructions.isEmpty
        ? nil : l10n.format(.tabQueuedInstructionsLabel, cell.queuedInstructions.count),
      action: { model.onSelect(i) },
      onMiddleClick: { model.onCloseTab(i) },
      divided: segment.isGroup,
      receded: !windowIsMain,
      editing: isEditing,
      editingText: $model.editingText,
      editFocusToken: model.editFocusToken,
      editPlaceholder: model.editingPlaceholder,
      onSubmit: { model.onCommitRename(model.editingText) },
      onCancel: { model.onCancelRename() }
    )
    .contextMenu { tabMenu(cell) }
    .frame(width: width)
    .modifier(
      TabArrivalGrowth(progress: arrival?.progress ?? 1, isArriving: arrival != nil, width: width)
    )
    .offset(x: grabbed.map(Self.cellOffset) ?? 0)
    .zIndex(grabbed == nil ? 0 : 1)
    .opacity(grabbed == nil ? 1 : 0.85)
    .id(i)
  }
}

private struct StatusWorktreeButton: View {
  let width: CGFloat
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Radius.sm)
    HStack(spacing: StatusRowView.worktreeButtonSpacing) {
      MarkGlyph(kind: .branch, width: StatusRowView.worktreeGlyphSize, color: foreground)
      Text(verbatim: StatusRowView.worktreeButtonLabel)
        .font(Font.theme.chrome)
        .foregroundStyle(foreground)
        .lineLimit(1)
    }
    .frame(width: width, height: Chrome.tabHeight)
    .background(shape.fill(hovering ? Color.theme.hoverFill : Color.clear))
    .overlay(
      shape.strokeBorder(
        hovering ? Color.theme.accentPrimary.opacity(0.5) : Color.theme.createDashBorder,
        style: StrokeStyle(lineWidth: Theme.Stroke.hairline, dash: [3, 3]))
    )
    .contentShape(Rectangle())
    .onTapGesture(perform: action)
    .onHover { hovering = $0 }
  }

  private var foreground: Color {
    hovering ? Color.theme.textPrimary : Color.theme.textSecondary
  }
}

private struct WindowDragArea: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView { DragView() }
  func updateNSView(_ nsView: NSView, context: Context) {}

  private final class DragView: NSView {
    override func mouseDown(with event: NSEvent) {
      if event.type == .leftMouseDown, event.clickCount == 1 {
        window?.performDrag(with: event)
      } else if event.clickCount >= 2 {
        handleDoubleClick()
      } else {
        super.mouseDown(with: event)
      }
    }

    private func handleDoubleClick() {
      switch AppPreferences.current.string(forKey: "AppleActionOnDoubleClick") {
      case "Minimize": window?.miniaturize(nil)
      case "None": break
      default: window?.zoom(nil)
      }
    }
  }
}
