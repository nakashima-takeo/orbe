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
              section: section, isFirst: index == 0, usageStore: model.target.usageStore,
              previewNow: model.target.previewNow)
            ForEach(section.rows) { row in
              rowView(row).id(row.id)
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

  private func rowView(_ row: HarnessModelPopoverRow) -> some View {
    let selected = model.selectedId == row.id
    return HStack(spacing: Theme.Layout.harnessPopoverRowGap) {
      if row.style == .setup {
        MarkGlyph(kind: .warning, width: 11, color: Color.theme.stateWaiting)
          .frame(width: Theme.Layout.harnessPopoverCheckWidth)
      } else {
        HarnessPopoverCheckSlot(isChecked: row.isCurrent)
      }
      Text(row.label)
        .font(
          row.style == .model ? Font.theme.harnessPopoverRowMono : Font.theme.harnessPopoverRow
        )
        .foregroundStyle(
          row.style == .info
            ? Color.theme.textMuted
            : (selected || row.isCurrent ? Color.theme.textPrimary : Color.theme.textSecondary)
        )
        .lineLimit(1)
        .truncationMode(.tail)
      if row.showsDefaultBadge {
        Text(l10n.string(.harnessModelPopoverDefaultBadge))
          .font(Font.theme.harnessUsageTag)
          .foregroundStyle(Color.theme.accentBright)
          .padding(.horizontal, Theme.Layout.harnessUsageTagPadX)
          .background(
            RoundedRectangle(cornerRadius: Theme.Layout.harnessUsageTagRadius)
              .fill(Color.theme.selectionFill)
          )
          .fixedSize()
      }
      Spacer(minLength: 0)
      if let trailing = row.trailing {
        Text(trailing)
          .font(Font.theme.harnessPopoverRowSub)
          .foregroundStyle(Color.theme.harnessTextSubtle)
          .lineLimit(1)
          .fixedSize()
      }
    }
    .padding(.horizontal, Theme.Layout.harnessPopoverRowPadX)
    .padding(.vertical, Theme.Layout.harnessPopoverRowPadY)
    .harnessPopoverRowBackground(isSelected: selected, isEnabled: row.isEnabled)
    .onHover { inside in if inside { model.hover(row.id) } }
    .onTapGesture { model.tap(row.id) }
  }
}

/// CLI 見出し（左に CLI 名、右に別 CLI 切替不可の理由か代表プールの使用量）。使用量の購読はこの末端に閉じる。
private struct HarnessModelPopoverSectionHeader: View {
  let section: HarnessModelPopoverSection
  let isFirst: Bool
  let usageStore: HarnessUsageStore?
  let previewNow: Date?

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      Text(section.kind.rawValue)
        .font(Font.theme.harnessPopoverSection)
        .foregroundStyle(Color.theme.harnessTextSubtle)
      Spacer(minLength: 0)
      if let reason = section.blockReason {
        Text(reason)
          .font(Font.theme.harnessPopoverRowSub)
          .foregroundStyle(Color.theme.stateWaiting)
          .lineLimit(1)
      } else if section.showsQuota, let pool {
        HarnessQuotaInlineText(pool: pool)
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

  private var pool: HarnessQuotaPool? {
    usageStore?.quota(for: section.kind)
      .primaryPool(forModel: section.quotaModel, at: previewNow ?? Date())
  }
}
