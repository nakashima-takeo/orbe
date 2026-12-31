import SwiftUI

struct HarnessSlashPopupView: View {
  let model: HarnessComposerModel
  let maxHeight: CGFloat

  @Environment(\.localization) private var localization
  @Environment(\.chromeFontResolver) private var fontResolver
  @State private var hoveredIndex: Int?

  var body: some View {
    GlassPanel(level: .popup, cornerRadius: Theme.Radius.md) {
      ScrollViewReader { proxy in
        ScrollView(.vertical) {
          LazyVStack(alignment: .leading, spacing: Theme.Space.hair) {
            ForEach(Array(model.slashCandidates.enumerated()), id: \.offset) { index, candidate in
              rowView(index: index, candidate: candidate)
                .id(index)
            }
          }
        }
        .contentMargins(Theme.Space.tick, for: .scrollContent)
        .frame(height: min(maxHeight, contentHeight))
        .onChange(of: model.slashSelectedIndex) { _, next in
          proxy.scrollTo(next)
        }
        .onChange(of: model.slashCandidates) {
          proxy.scrollTo(model.slashSelectedIndex)
        }
      }
    }
  }

  private var contentHeight: CGFloat {
    let count = CGFloat(model.slashCandidates.count)
    return count * Theme.Layout.harnessSlashRowHeight + (count - 1) * Theme.Space.hair
      + Theme.Space.tick * 2
  }

  private func rowView(index: Int, candidate: HarnessSlashCandidate) -> some View {
    let isSelected = index == model.slashSelectedIndex
    let isHovered = hoveredIndex == index
    return Button {
      model.completeSlashSelection(at: index, via: .click)
    } label: {
      HStack(spacing: Theme.Space.beat) {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: Theme.Space.beat) {
            nameLabel(candidate)
              .layoutPriority(1)
            descriptionLabel(candidate)
          }
          nameLabel(candidate)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        layerBadge(for: candidate.kind)
      }
      .padding(.horizontal, Theme.Layout.harnessSlashRowPadX)
      .frame(height: Theme.Layout.harnessSlashRowHeight)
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

  private func nameLabel(_ candidate: HarnessSlashCandidate) -> some View {
    Text(verbatim: "/\(candidate.name)")
      .font(Font.theme.harnessSlashCommand)
      .foregroundStyle(Color.theme.textPrimary)
      .lineLimit(1)
      .truncationMode(.tail)
      .frame(minWidth: Theme.Layout.harnessSlashCommandMinWidth, alignment: .leading)
  }

  private func descriptionLabel(_ candidate: HarnessSlashCandidate) -> some View {
    let description =
      candidate.kind == .command
      ? localization.string(.harnessSlashModelDesc) : candidate.description
    let minWidth = Theme.Layout.harnessSlashDescriptionMinWidth
    return fontResolver.text(description, base: Theme.Typography.harnessInquiryDescription)
      .font(Font.theme.harnessInquiryDescription)
      .foregroundStyle(Color.theme.textMuted)
      .lineLimit(1)
      .truncationMode(.tail)
      .frame(minWidth: minWidth, idealWidth: minWidth, maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder
  private func layerBadge(for kind: HarnessSlashCandidate.Kind) -> some View {
    switch kind {
    case .command:
      layerLabel(localization.string(.harnessSlashCommandLayer))
    case .cliCommand(let cli):
      layerLabel(cli.rawValue)
    case .skill(let source, let overridesUser):
      HStack(spacing: Theme.Space.tick) {
        layerLabel(
          localization.string(
            source == .repository ? .harnessExtensionSourceRepository : .harnessExtensionSourceUser)
        )
        if overridesUser {
          MarkGlyph(
            kind: .arrowUp,
            width: Theme.Layout.harnessSlashArrowSize,
            color: Color.theme.accentBright
          )
        }
      }
    }
  }

  private func layerLabel(_ text: String) -> some View {
    Text(verbatim: text)
      .font(Font.theme.harnessMeta)
      .foregroundStyle(Color.theme.harnessTextSubtle)
      .fixedSize()
  }
}
