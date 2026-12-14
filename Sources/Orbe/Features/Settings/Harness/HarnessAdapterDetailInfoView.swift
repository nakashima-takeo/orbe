import SwiftUI

/// CLI 詳細面の下段に表示する「検出と版の内訳」「手動導入の案内」カードビュー。
struct HarnessAdapterDetailInfoView: View {
  let model: HarnessAdapterRows.DetailInfoModel

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.step) {
      breakdownCard
      if !model.manualNotes.isEmpty {
        manualCard
      }
    }
    .padding(.horizontal, Theme.Space.bar)
    .padding(.top, Theme.Space.note)
    .padding(.bottom, Theme.Space.beat)
  }

  private var breakdownCard: some View {
    VStack(alignment: .leading, spacing: Theme.Space.note) {
      Text(model.breakdownTitle)
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)

      Grid(
        alignment: .leadingFirstTextBaseline,
        horizontalSpacing: Theme.Space.beat, verticalSpacing: Theme.Space.tick
      ) {
        ForEach(Array(model.breakdownItems.enumerated()), id: \.offset) { _, item in
          GridRow {
            Text(item.label)
              .font(Font.theme.meta)
              .foregroundStyle(Color.theme.textMuted)
              .fixedSize(horizontal: true, vertical: false)
            Text(item.value)
              .font(Font.theme.codeSmall)
              .foregroundStyle(Color.theme.textSecondary)
              .fixedSize(horizontal: false, vertical: true)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
        }
      }

      if !model.breakdownNotes.isEmpty {
        Rectangle()
          .fill(Color.theme.surface1)
          .frame(height: Theme.Stroke.hairline)
          .padding(.vertical, Theme.Space.hair)

        VStack(alignment: .leading, spacing: Theme.Space.tick) {
          ForEach(Array(model.breakdownNotes.enumerated()), id: \.offset) { _, note in
            HStack(alignment: .top, spacing: Theme.Space.note) {
              MarkGlyph(kind: .warning, width: 10, color: Color.theme.stateWaiting)
                .padding(.top, 2)
              Text(note)
                .font(Font.theme.meta)
                .foregroundStyle(Color.theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
          }
        }
      }
    }
    .padding(.vertical, Theme.Space.step)
    .padding(.horizontal, Theme.Space.beat)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Color.theme.bgSunken))
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.md)
        .strokeBorder(Color.theme.surface1, lineWidth: Theme.Stroke.hairline))
  }

  private var manualCard: some View {
    VStack(alignment: .leading, spacing: Theme.Space.note) {
      Text(model.manualTitle)
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)

      VStack(alignment: .leading, spacing: Theme.Space.hair) {
        ForEach(Array(model.manualNotes.enumerated()), id: \.offset) { _, note in
          Text(note)
            .font(Font.theme.meta)
            .foregroundStyle(Color.theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
    .padding(.vertical, Theme.Space.step)
    .padding(.horizontal, Theme.Space.beat)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Color.theme.bgSunken))
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.md)
        .strokeBorder(Color.theme.surface1, lineWidth: Theme.Stroke.hairline))
  }
}
