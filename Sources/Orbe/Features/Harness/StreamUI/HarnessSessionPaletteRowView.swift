import SwiftUI

struct HarnessSessionPaletteRowView: View {
  static let maxVisualIndentDepth = 4

  let row: HarnessSessionsPaletteModel.Row
  let isSelected: Bool

  @Environment(\.localization) private var localization
  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    let isEmphasized = row.isRoot || row.isCurrent
    let nameBaseFont =
      isEmphasized
      ? Theme.Typography.harnessPopoverSessionRowStrong
      : Theme.Typography.harnessPopoverSessionRow
    let nameFont =
      isEmphasized
      ? Font.theme.harnessPopoverSessionRowStrong
      : Font.theme.harnessPopoverSessionRow
    let name = HarnessSessionPresentation.shortName(
      id: row.summary.id, isRoot: row.isRoot, agent: row.summary.agent,
      localization: localization)
    let modelLabel = HarnessModelPairParts.modelPair(
      kind: row.summary.kind, model: row.summary.model
    ).shortDisplayLabel

    HStack(spacing: 0) {
      HarnessSessionStateGlyph(
        state: row.summary.state,
        size: Theme.Layout.harnessPopoverSessionGlyphSize
      )
      .frame(width: Theme.Layout.harnessPopoverSessionGlyphSlotWidth, alignment: .center)
      .fixedSize()
      .padding(.trailing, Theme.Space.step)

      fontResolver.text(name, base: nameBaseFont)
        .font(nameFont)
        .foregroundStyle(
          (isEmphasized || isSelected) ? Color.theme.textPrimary : Color.theme.textSecondary
        )
        .lineLimit(1)
        .truncationMode(.tail)

      if let id = row.disambiguationId {
        Text(verbatim: id)
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.harnessTextSubtle)
          .fixedSize()
          .padding(.leading, Theme.Space.tick)
      }

      if row.isCurrent {
        MarkGlyph(
          kind: .success,
          width: Theme.Layout.harnessPopoverSessionCheckSize,
          color: Color.theme.accentBright
        )
        .fixedSize()
        .padding(.leading, Theme.Space.tick)
      }

      Spacer(minLength: Theme.Space.step)
        .layoutPriority(-1)

      if row.inquiryCount > 0 {
        Text(localization.format(.harnessSessionWaitingBadge, row.inquiryCount))
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.stateWaiting)
          .fixedSize()
          .padding(.trailing, Theme.Space.step)
      }

      Text(verbatim: modelLabel)
        .font(Font.theme.harnessMeta)
        .foregroundStyle(Color.theme.harnessTextSubtle)
        .lineLimit(1)
        .truncationMode(.tail)
    }
    .padding(
      .leading,
      CGFloat(min(row.depth, Self.maxVisualIndentDepth))
        * Theme.Layout.harnessPopoverSessionIndent)
  }
}
