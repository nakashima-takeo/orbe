import SwiftUI

struct PaletteCard: View {
  @Bindable var model: PaletteModel
  let maxHeight: CGFloat
  @FocusState private var focus: PaletteFocus?
  @State private var chromeHeight: CGFloat = 0

  static let capHeight: CGFloat = 320

  static let listPadding: CGFloat = Theme.Space.note

  static func listMaxHeight(maxHeight: CGFloat, chromeHeight: CGFloat) -> CGFloat {
    min(capHeight, max(0, maxHeight - chromeHeight - listPadding * 2))
  }

  private var listMaxHeight: CGFloat {
    Self.listMaxHeight(maxHeight: maxHeight, chromeHeight: chromeHeight)
  }

  static func customBodyMaxHeight(maxHeight: CGFloat, chromeHeight: CGFloat) -> CGFloat {
    max(0, maxHeight - chromeHeight)
  }

  private var customBodyMaxHeight: CGFloat {
    Self.customBodyMaxHeight(maxHeight: maxHeight, chromeHeight: chromeHeight)
  }

  var body: some View {
    GlassPanel(
      level: model.surface, cornerRadius: Theme.Glass.radius(.panel),
      materialOverride: .hudWindow, elevationOverride: .panel,
      borderColor: Color(nsColor: Theme.Glass.border(.panel))
    ) {
      VStack(alignment: .leading, spacing: 0) {
        if model.fieldVisible || model.breadcrumb != nil {
          VStack(alignment: .leading, spacing: 0) {
            header
            divider
          }
          .background(chromeProbe)
        }

        if !model.segments.isEmpty {
          segmentBar.background(chromeProbe)
        }
        if !model.caption.isEmpty {
          captionLine.background(chromeProbe)
        }

        if let customBody = model.customBody, !model.rows.isEmpty, customBodyMaxHeight > 0 {
          combinedBodyView(customBody, maxHeight: customBodyMaxHeight)
        } else if let customBody = model.customBody, customBodyMaxHeight > 0 {
          ScrollView {
            customBody
              .environment(\.paletteFocusToken, model.focusToken)
          }
          .frame(maxHeight: customBodyMaxHeight)
          .fixedSize(horizontal: false, vertical: true)
          .clipped()
          .scrollIndicators(.automatic)
        } else if !model.rows.isEmpty, listMaxHeight > 0 {
          ScrollViewReader { proxy in
            ScrollView { rowStackView }
              .frame(maxHeight: listMaxHeight)
              .fixedSize(horizontal: false, vertical: true)
              .scrollIndicators(.automatic)
              .onChange(of: model.selected) { proxy.scrollTo(model.selected) }
              .onChange(of: listMaxHeight) { proxy.scrollTo(model.selected) }
              .onAppear { proxy.scrollTo(model.selected) }
              .padding(Self.listPadding)
          }
        }

        if !model.hint.isEmpty || !model.hintKeys.isEmpty {
          VStack(alignment: .leading, spacing: 0) {
            divider
            Group {
              if model.hintKeys.isEmpty {
                Text(model.hint)
                  .foregroundStyle(Color.theme.textMuted)
                  .padding(.horizontal, Theme.Space.bar)
                  .padding(.vertical, Theme.Space.step + Theme.Space.hair)
              } else {
                HStack(spacing: Theme.Space.beat + Theme.Space.hair) {
                  ForEach(model.hintKeys) { hintKey in
                    HStack(spacing: Theme.Space.tick) {
                      Text(hintKey.key).foregroundStyle(Color.theme.textSecondary)
                      Text(hintKey.label).foregroundStyle(Color.theme.textMuted)
                    }
                  }
                }
                .padding(.horizontal, Theme.Space.span)
                .padding(.vertical, 9)
              }
            }
            .font(Font.theme.meta)
          }
          .background(chromeProbe)
        }
      }
    }
    .frame(maxHeight: maxHeight, alignment: .top)
    .onPreferenceChange(ChromeHeightKey.self) { chromeHeight = $0 }
    .modifier(PaletteCardKeyCapture(model: model, focus: $focus))
    .simultaneousGesture(TapGesture().onEnded { model.focus() })
    .onChange(of: model.focusToken, initial: true) {
      if model.isCustomBodyOnly {
        if model.customBodyFocusesCard {
          focus = .card
        } else if focus == .field {
          focus = nil
        }
      } else {
        focus = model.fieldVisible ? .field : .card
      }
    }
  }

  private var chromeProbe: some View {
    GeometryReader { proxy in
      Color.clear.preference(key: ChromeHeightKey.self, value: proxy.size.height)
    }
  }

  private var divider: some View {
    Rectangle().fill(Color.theme.surface1).frame(height: Theme.Stroke.hairline)
  }

  private var segmentBar: some View {
    let isCustom = model.isCustomBodyOnly
    return PaletteSegmentBar(
      items: model.segments,
      isActive: { $0.active },
      onSelect: { index, _ in model.onTapSegment(index) },
      label: { segment, _ in
        HStack(spacing: Theme.Space.note) {
          if let glyph = segment.glyph {
            StatusGlyphView(kind: glyph, size: 12)
          }
          Text(segment.label)
          segmentIndicatorView(segment.indicator)
        }
      }
    )
    .padding(.horizontal, isCustom ? Theme.Space.bar : Theme.Space.step)
    .padding(.top, isCustom ? Theme.Space.beat : Theme.Space.step)
    .padding(.bottom, isCustom ? Theme.Space.step : Theme.Space.hair)
  }

  @ViewBuilder
  private func segmentIndicatorView(_ indicator: PaletteModel.SegmentIndicator) -> some View {
    switch indicator {
    case .none: EmptyView()
    case .saved: Circle().fill(Color.theme.accentPrimary).frame(width: 5, height: 5)
    case .dirty:
      Circle().strokeBorder(Color.theme.stateWaiting, lineWidth: 1.3).frame(width: 5, height: 5)
    }
  }

  private var captionLine: some View {
    Text(model.caption)
      .font(Font.theme.meta)
      .foregroundStyle(Color.theme.textMuted)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, Theme.Space.bar)
      .padding(.top, Theme.Space.tick)
  }

  private var header: some View {
    HStack(spacing: 0) {
      Text("◐")
        .font(Font.theme.title)
        .foregroundStyle(Color.theme.glyphGradient)
      if let breadcrumb = model.breadcrumb {
        Text(breadcrumb)
          .font(Font.theme.title)
          .foregroundStyle(
            model.fieldVisible ? Color.theme.textSecondary : Color.theme.textPrimary
          )
          .lineLimit(1)
          .fixedSize(horizontal: model.fieldVisible, vertical: false)
          .frame(maxWidth: model.fieldVisible ? nil : .infinity, alignment: .leading)
          .padding(.leading, Theme.Space.beat)
      }
      queryField
        .padding(.leading, model.fieldVisible ? Theme.Space.beat : 0)
        .frame(
          minWidth: model.fieldVisible ? 92 : 0,
          maxWidth: model.fieldVisible ? .infinity : 0
        )
        .layoutPriority(-1)
        .opacity(model.fieldVisible ? 1 : 0)
        .allowsHitTesting(model.fieldVisible)
      if !model.headerPills.isEmpty {
        HStack(spacing: Theme.Space.note) {
          ForEach(model.headerPills) { pill in
            PaletteHeaderPillView(pill: pill)
          }
        }
        .padding(.leading, Theme.Space.step)
      }
    }
    .padding(.horizontal, Theme.Space.span)
    .padding(.vertical, Theme.Space.bar)
  }

  private var queryBinding: Binding<String> {
    Binding(
      get: { model.query },
      set: { edited in
        guard edited != model.query else { return }
        model.query = edited
        model.onQueryChange()
      })
  }

  private var queryField: some View {
    TextField("", text: queryBinding)
      .textFieldStyle(.plain)
      .font(Font.theme.title)
      .foregroundStyle(Color.theme.textPrimary)
      .focused($focus, equals: .field)
      .imePlaceholder(
        model.placeholder, showWhenEmpty: model.query.isEmpty, focused: focus == .field,
        font: Font.theme.title, color: Color.theme.textMuted
      )
      .frame(maxWidth: .infinity)
      .onSubmitIgnoringKeyRepeat { model.onActivate() }
      .onKeyPress(.rightArrow) { model.onRight() ? .handled : .ignored }
      .onKeyPress(.leftArrow) {
        guard model.fieldIsFilter else { return .ignored }
        model.onLeft()
        return .handled
      }
      .onKeyPress(keys: [.backspace]) { press in
        guard model.fieldIsFilter, model.query.isEmpty,
          KeyInput(press).modifiers.isEmpty
        else { return .ignored }
        model.onDelete()
        return .handled
      }
  }

  var rowStackView: some View {
    VStack(spacing: 0) {
      ForEach(Array(model.rows.enumerated()), id: \.offset) { i, row in
        rowView(i, row)
          .id(i)
      }
    }
  }

  @ViewBuilder private func rowView(_ i: Int, _ row: PaletteModel.RowItem) -> some View {
    let selected = i == model.selected && row.enabled
    let tap: () -> Void = { if row.enabled { model.onTapRow(i) } }
    let hoverEnter: () -> Void = { if row.enabled { model.hoverSelect(i) } }
    if let customContent = row.customContent {
      SelectableRow(
        selected: selected, action: tap, onHoverEnter: hoverEnter,
        trailingHoverActions: row.trailingHoverActions
      ) { customContent }
      .opacity(row.dimmed && !selected ? Theme.Opacity.dormant : 1)
      .id(row.stableId ?? "\(i)")
    } else {
      PaletteRow(
        title: row.label, selected: selected, showsChevron: row.chevron,
        kind: rowKind(row, isFirst: i == 0),
        inherited: row.inherited, leading: row.leading, detail: row.detail,
        trailing: model.rowAccessory.flatMap { $0.row == i ? $0.view : nil },
        action: tap, onHoverEnter: hoverEnter)
    }
  }

  private func rowKind(_ row: PaletteModel.RowItem, isFirst: Bool) -> PaletteRow.Kind {
    if row.sectionHeader { return .sectionHeader(isFirst: isFirst) }
    if row.createStyle { return .createAction }
    if !row.enabled { return row.failure ? .failure : .info }
    return row.dimmed ? .dormant : .normal
  }
}

private struct PaletteHeaderPillView: View {
  let pill: PaletteModel.HeaderPill
  @State private var isHovered = false

  var body: some View {
    if let onTap = pill.onTap {
      Button(action: onTap) { label }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(pill.help ?? "")
    } else {
      label
    }
  }

  private var label: some View {
    Text(pill.label)
      .font(Font.theme.meta)
      .foregroundStyle(pill.accent ? Color.theme.accentBright : Color.theme.textMuted)
      .lineLimit(1)
      .truncationMode(.tail)
      .padding(.horizontal, Theme.Space.step)
      .padding(.vertical, Theme.Space.hair)
      .background(RoundedRectangle(cornerRadius: Theme.Radius.sm).fill(fill))
      .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
  }

  private var fill: Color {
    if pill.accent { return Color.theme.tintAccent }
    return isHovered && pill.onTap != nil ? Color.theme.hoverFill : Color.theme.smallPillFill
  }
}
