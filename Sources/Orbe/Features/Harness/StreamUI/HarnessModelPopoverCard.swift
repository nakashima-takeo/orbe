import SwiftUI

/// 統合モデルポップオーバーの中身（検索欄・任意の状態帯・CLI 別の一覧）。器（`GlassPanel`）と位置は
/// `HarnessAnchoredPopoverOverlay` が与える。
struct HarnessModelPopoverCard: View {
  @Bindable var model: HarnessModelPaletteModel
  /// 器に許す最大の高さ。一覧はここから検索欄・状態帯の高さを引いた残りと `310pt` の小さい方で内部スクロールする。
  let maxHeight: CGFloat
  @FocusState private var focus: PaletteFocus?
  @State private var listHeight: CGFloat = 0
  @State private var chromeHeight: CGFloat = 0
  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(spacing: 0) {
      VStack(spacing: 0) {
        searchField
        if let status = model.statusBand {
          HarnessPopoverStatusBand(status: status)
        }
      }
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: {
        chromeHeight = $0
      }
      list
    }
    .background(MouseMovedDetector { model.modality = .pointer })
    .focusable()
    .focusEffectDisabled()
    .focused($focus, equals: .card)
    .harnessPopoverKeyCapture(
      hasField: true,
      onMove: { model.move($0) },
      onJump: { model.jump($0) },
      onActivate: { model.activate() },
      onEscape: { model.onDismiss?() }
    )
    .simultaneousGesture(TapGesture().onEnded { model.focus() })
    .onChange(of: model.focusToken, initial: true) { focus = .field }
    .onChange(of: model.target.policy.revision) { model.sync() }
    .onChange(of: model.target.modelProbeStore?.statusByKind) { model.sync() }
    .onChange(of: model.target.modelProbeStore?.cacheRevision) { model.sync() }
  }

  private var searchField: some View {
    HStack(spacing: Theme.Space.step) {
      MarkGlyph(
        kind: .search, width: Theme.Layout.harnessPopoverSearchGlyph,
        color: Color.theme.harnessTextSubtle)
      TextField("", text: $model.query)
        .textFieldStyle(.plain)
        .font(Font.theme.harnessPopoverField)
        .foregroundStyle(Color.theme.textPrimary)
        .focused($focus, equals: .field)
        .imePlaceholder(
          l10n.string(.harnessModelPopoverPlaceholder), showWhenEmpty: model.query.isEmpty,
          focused: focus == .field, font: Font.theme.harnessPopoverField,
          color: Color.theme.textMuted
        )
        .onSubmitIgnoringKeyRepeat { model.activate() }
    }
    .padding(.horizontal, Theme.Layout.harnessPopoverSearchPadX)
    .padding(.vertical, Theme.Layout.harnessPopoverSearchPadY)
    .overlay(alignment: .bottom) {
      Rectangle().fill(Color.theme.surface1).frame(height: Theme.Stroke.hairline)
    }
  }

  private var list: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 1) {
          ForEach(Array(model.content.sections.enumerated()), id: \.element.id) { index, section in
            HarnessModelPopoverSectionHeader(
              section: section, isFirst: index == 0, now: now,
              threshold: model.content.threshold,
              onFetch: { model.fetchModels(for: section.kind, force: $0) })
            ForEach(section.groups) { group in
              if let pool = group.pool {
                HarnessModelPopoverPoolSubheader(
                  pool: pool, isReserved: group.isPoolReserved, now: now,
                  threshold: model.content.threshold)
              }
              ForEach(group.rows) { row in
                rowView(row).id(row.id)
              }
            }
          }
          if let message = model.content.emptyMessage {
            Text(message)
              .font(Font.theme.harnessPopoverRowSub)
              .foregroundStyle(Color.theme.textMuted)
              .frame(maxWidth: .infinity)
              .padding(.vertical, Theme.Space.bar)
          }
        }
        .padding(Theme.Layout.harnessPopoverListPad)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          listHeight = $0
        }
      }
      .scrollIndicators(.automatic)
      .frame(
        height: min(
          listHeight, Theme.Layout.harnessPopoverListMaxHeight, max(0, maxHeight - chromeHeight))
      )
      .onChange(of: model.selectedId) { _, id in
        guard let id, model.modality == .keyboard else { return }
        proxy.scrollTo(id)
      }
    }
  }

  private var now: Date { model.target.previewNow ?? Date() }

  private func rowView(_ row: HarnessModelPopoverRow) -> some View {
    let selected = model.selectedId == row.id
    return HStack(spacing: Theme.Layout.harnessPopoverRowGap) {
      leadingSlot(row)
      Text(row.label)
        .font(labelFont(row.style))
        .foregroundStyle(labelColor(row, selected: selected))
        .lineLimit(row.style == .error ? nil : 1)
        .truncationMode(.tail)
        .fixedSize(horizontal: false, vertical: row.style == .error)
      Spacer(minLength: 0)
      if let trailing = row.trailing {
        Text(trailing)
          .font(
            row.trailingTone == .danger
              ? Font.theme.harnessPopoverRowSubMono : Font.theme.harnessPopoverRowSub
          )
          .foregroundStyle(
            row.trailingTone == .danger ? Color.theme.danger : Color.theme.harnessTextSubtle
          )
          .lineLimit(1)
          .fixedSize()
      }
    }
    .padding(.horizontal, Theme.Layout.harnessPopoverRowPadX)
    .padding(.vertical, Theme.Layout.harnessPopoverRowPadY)
    .harnessPopoverRowBackground(isSelected: selected, isEnabled: !row.dimsAsDisabled)
    .opacity(row.isUnavailable ? Theme.Opacity.harnessPopoverRowUnavailable : 1)
    .onHover { inside in if inside { model.hover(row.id) } }
    .onTapGesture { model.tap(row.id) }
  }

  @ViewBuilder
  private func leadingSlot(_ row: HarnessModelPopoverRow) -> some View {
    switch row.style {
    case .setup:
      MarkGlyph(kind: .warning, width: 11, color: Color.theme.stateWaiting)
        .frame(width: Theme.Layout.harnessPopoverCheckWidth)
    case .error:
      MarkGlyph(kind: .warning, width: 11, color: Color.theme.danger)
        .frame(width: Theme.Layout.harnessPopoverCheckWidth)
    case .model, .phrase, .info:
      HarnessPopoverCheckSlot(isChecked: row.isCurrent)
    }
  }

  private func labelFont(_ style: HarnessModelPopoverRow.Style) -> Font {
    switch style {
    case .model: Font.theme.harnessPopoverRowMono
    case .error: Font.theme.harnessPopoverRowSub
    case .phrase, .setup, .info: Font.theme.harnessPopoverRow
    }
  }

  private func labelColor(_ row: HarnessModelPopoverRow, selected: Bool) -> Color {
    switch row.style {
    case .info: Color.theme.textMuted
    case .error: Color.theme.danger
    case .model, .phrase, .setup:
      selected || row.isCurrent ? Color.theme.textPrimary : Color.theme.textSecondary
    }
  }
}

/// CLI 見出し（左に CLI 名、右に別 CLI 切替不可の理由か代表プールの使用量と、モデル候補の取得／再取得ボタン）。
private struct HarnessModelPopoverSectionHeader: View {
  let section: HarnessModelPopoverSection
  let isFirst: Bool
  let now: Date
  let threshold: HarnessFallbackThreshold
  let onFetch: (_ force: Bool) -> Void

  @State private var isActionHovered = false
  @Environment(\.localization) private var l10n

  var body: some View {
    Group {
      if section.headerFetchAction == .fetch {
        ViewThatFits(in: .horizontal) {
          headerRow(compactAction: false, truncatesMeta: false)
          headerRow(compactAction: true, truncatesMeta: false)
          headerRow(compactAction: true, truncatesMeta: true)
        }
      } else {
        ViewThatFits(in: .horizontal) {
          headerRow(compactAction: true, truncatesMeta: false)
          headerRow(compactAction: true, truncatesMeta: true)
        }
      }
    }
    .padding(.horizontal, Theme.Layout.harnessPopoverRowPadX)
    .padding(
      .top,
      isFirst
        ? Theme.Layout.harnessPopoverSectionPadBottom : Theme.Layout.harnessPopoverSectionPadTop
    )
    .padding(.bottom, Theme.Layout.harnessPopoverSectionPadBottom)
  }

  private var hasMeta: Bool {
    section.blockReason != nil || section.isHeaderPoolReserved || section.headerPool != nil
  }

  private func headerRow(compactAction: Bool, truncatesMeta: Bool) -> some View {
    HStack(spacing: 0) {
      Text(section.kind.rawValue)
        .font(Font.theme.harnessPopoverSection)
        .foregroundStyle(Color.theme.harnessTextSubtle)
        .lineLimit(1)
        .fixedSize()
      Spacer(minLength: Theme.Space.step)
        .layoutPriority(-1)
      if let reason = section.blockReason {
        metaReason(reason, truncates: truncatesMeta)
      } else if section.isHeaderPoolReserved {
        HarnessReservedInlineText(allowsTruncation: truncatesMeta)
      } else if let pool = section.headerPool {
        HarnessQuotaInlineText(
          pool: pool, now: now, threshold: threshold, allowsTruncation: truncatesMeta)
      }
      if let action = section.headerFetchAction {
        actionButton(action, compact: compactAction)
          .padding(.leading, hasMeta ? Theme.Layout.harnessUsageInlineGap : 0)
      }
    }
  }

  @ViewBuilder
  private func metaReason(_ reason: String, truncates: Bool) -> some View {
    if truncates {
      Text(reason)
        .font(Font.theme.harnessPopoverRowSub)
        .foregroundStyle(Color.theme.stateWaiting)
        .lineLimit(1)
        .truncationMode(.tail)
    } else {
      Text(reason)
        .font(Font.theme.harnessPopoverRowSub)
        .foregroundStyle(Color.theme.stateWaiting)
        .lineLimit(1)
        .fixedSize()
    }
  }

  private func actionButton(
    _ action: HarnessModelPopoverSection.HeaderFetchAction,
    compact: Bool
  ) -> some View {
    Button {
      onFetch(action == .refetch)
    } label: {
      Group {
        if action == .fetch && !compact {
          HStack(spacing: Theme.Space.tick) {
            actionGlyph(action)
            Text(
              l10n.string(
                section.isFetching ? .harnessUsageLoading : .harnessModelPopoverFetchAction)
            )
            .font(Font.theme.harnessPopoverRowSub)
            .foregroundStyle(
              section.isFetching ? Color.theme.textMuted : Color.theme.accentBright)
          }
          .lineLimit(1)
          .fixedSize()
        } else {
          actionGlyph(action)
            .frame(width: Theme.Layout.harnessPopoverCheckWidth)
            .fixedSize()
        }
      }
      .padding(.vertical, Theme.Space.hair)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { isActionHovered = $0 }
    .disabled(section.isFetching)
    .help(actionHelp(action))
    .accessibilityLabel(actionAccessibilityLabel(action))
  }

  @ViewBuilder
  private func actionGlyph(_ action: HarnessModelPopoverSection.HeaderFetchAction) -> some View {
    if section.isFetching {
      StatusGlyphView(kind: .working, size: Theme.Layout.harnessUsageRefreshGlyph)
    } else {
      let color: Color =
        switch action {
        case .fetch: Color.theme.accentBright
        case .refetch: isActionHovered ? Color.theme.textPrimary : Color.theme.harnessTextSubtle
        }
      MarkGlyph(kind: .refresh, width: Theme.Layout.harnessUsageRefreshGlyph, color: color)
    }
  }

  private func actionHelp(_ action: HarnessModelPopoverSection.HeaderFetchAction) -> String {
    if section.isFetching { return l10n.string(.harnessModelPopoverFetchingModels) }
    switch action {
    case .fetch: return "\(l10n.string(.harnessModelPopoverFetchModels)) (⌘R)"
    case .refetch: return "\(l10n.string(.harnessModelPopoverRefetchModels)) (⌘R)"
    }
  }

  private func actionAccessibilityLabel(
    _ action: HarnessModelPopoverSection.HeaderFetchAction
  ) -> String {
    if section.isFetching { return l10n.string(.harnessModelPopoverFetchingModels) }
    switch action {
    case .fetch: return l10n.string(.harnessModelPopoverFetchModels)
    case .refetch: return l10n.string(.harnessModelPopoverRefetchModels)
    }
  }
}

/// 利用枠ごとのサブ見出し（左に枠名、右にその枠の使用量）。
private struct HarnessModelPopoverPoolSubheader: View {
  let pool: HarnessQuotaPool
  let isReserved: Bool
  let now: Date
  let threshold: HarnessFallbackThreshold

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      Text(verbatim: pool.label ?? HarnessTextSanitizer.sanitizeTitle(pool.id, limit: 80))
        .font(Font.theme.harnessPopoverPoolLabel)
        .foregroundStyle(Color.theme.harnessTextSubtle)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: 0)
      if isReserved {
        HarnessReservedInlineText()
      } else {
        HarnessQuotaInlineText(pool: pool, now: now, threshold: threshold)
      }
    }
    .padding(.leading, Theme.Layout.harnessPopoverPoolPadLeading)
    .padding(.trailing, Theme.Layout.harnessPopoverRowPadX)
    .padding(.top, Theme.Layout.harnessPopoverPoolPadTop)
    .padding(.bottom, Theme.Layout.harnessPopoverPoolPadBottom)
  }
}

/// 見出し右端の `温存中`（使用量の代わりに控えめに示す）。
private struct HarnessReservedInlineText: View {
  var allowsTruncation = false
  @Environment(\.localization) private var l10n

  var body: some View {
    if allowsTruncation {
      Text(l10n.string(.harnessUsageReservedInline))
        .font(Font.theme.harnessPopoverRowSub)
        .foregroundStyle(Color.theme.harnessTextSubtle)
        .lineLimit(1)
        .truncationMode(.tail)
    } else {
      Text(l10n.string(.harnessUsageReservedInline))
        .font(Font.theme.harnessPopoverRowSub)
        .foregroundStyle(Color.theme.harnessTextSubtle)
        .lineLimit(1)
        .fixedSize()
    }
  }
}
