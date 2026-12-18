import SwiftUI

/// 入力欄の上（ドラフトではカードの下）に浮遊表示する `/` スラッシュ補完ポップアップ（`/model`＋信頼済み有効スキル）。
struct HarnessSlashPopupView: View {
  let model: HarnessComposerModel
  /// 一覧の最大の高さ（画面の残りの高さで縮める）。
  let maxHeight: CGFloat

  @Environment(\.localization) private var localization
  @Environment(\.chromeFontResolver) private var fontResolver
  @State private var hoveredIndex: Int?

  var body: some View {
    GlassPanel(level: .popup, cornerRadius: Theme.Radius.md) {
      ScrollViewReader { proxy in
        ScrollView(.vertical) {
          VStack(alignment: .leading, spacing: Theme.Space.hair) {
            ForEach(model.slashCandidates.indices, id: \.self) { index in
              rowView(index: index, candidate: model.slashCandidates[index])
                .id(index)
            }
          }
          .padding(Theme.Space.tick)
        }
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: model.slashSelectedIndex) { _, next in
          proxy.scrollTo(next)
        }
      }
    }
  }

  private func rowView(index: Int, candidate: HarnessSlashCandidate) -> some View {
    let isSelected = index == model.slashSelectedIndex
    let isHovered = hoveredIndex == index
    let description =
      candidate.kind == .command
      ? localization.string(.harnessSlashModelDesc) : candidate.description

    return Button {
      model.completeSlashSelection(at: index, via: .click)
    } label: {
      HStack(spacing: Theme.Space.beat) {
        Text(verbatim: "/\(candidate.name)")
          .font(Font.theme.harnessSlashCommand)
          .foregroundStyle(Color.theme.textPrimary)
          .frame(minWidth: Theme.Layout.harnessSlashCommandMinWidth, alignment: .leading)
          .lineLimit(1)
        fontResolver.text(description, base: Theme.Typography.harnessInquiryDescription)
          .font(Font.theme.harnessInquiryDescription)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading)
        layerBadge(for: candidate.kind)
      }
      .padding(.horizontal, Theme.Layout.harnessSlashRowPadX)
      .padding(.vertical, Theme.Layout.harnessSlashRowPadY)
      .background(
        isSelected
          ? Color.theme.selectionFill
          : (isHovered ? Color.theme.hoverFill : Color.clear)
      )
      .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessSlashRowRadius))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hoveredIndex = $0 ? index : (hoveredIndex == index ? nil : hoveredIndex) }
  }

  @ViewBuilder
  private func layerBadge(for kind: HarnessSlashCandidate.Kind) -> some View {
    switch kind {
    case .command:
      Text(localization.string(.harnessSlashCommandLayer))
        .font(Font.theme.harnessMeta)
        .foregroundStyle(Color.theme.harnessTextSubtle)
        .fixedSize()
    case .skill(let source, let overridesUser):
      HStack(spacing: Theme.Space.tick) {
        Text(
          localization.string(
            source == .repository ? .harnessRoleSourceRepository : .harnessRoleSourceUser)
        )
        .font(Font.theme.harnessMeta)
        .foregroundStyle(Color.theme.harnessTextSubtle)
        if overridesUser {
          MarkGlyph(
            kind: .arrowUp,
            width: Theme.Layout.harnessSlashArrowSize,
            color: Color.theme.accentBright
          )
        }
      }
      .fixedSize()
    }
  }
}
