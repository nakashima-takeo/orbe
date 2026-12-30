import SwiftUI

struct PaletteRow: View {
  enum Kind: Equatable {
    case normal, dormant, info, failure, createAction, sectionHeader(isFirst: Bool)
  }

  let title: String
  var selected: Bool = false
  var showsChevron: Bool = true
  var kind: Kind = .normal
  var inherited: Bool = false
  var leading: AnyView?
  var detail: String?
  var detailIsFailure = false
  var trailing: AnyView?
  var action: () -> Void = {}
  var onHoverEnter: () -> Void = {}

  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    switch kind {
    case .sectionHeader(let isFirst):
      HStack {
        Text(title)
          .font(Font.theme.sectionLabel)
          .tracking(Theme.Typography.trackingLabel)
          .foregroundStyle(Color.theme.textMuted)
        Spacer(minLength: 0)
      }
      .padding(.top, isFirst ? Theme.Space.tick : Theme.Space.step + Theme.Space.hair)
      .padding(.bottom, Theme.Space.hair)
      .padding(.horizontal, Theme.Space.step + Theme.Space.hair)

    case .info, .failure:
      HStack {
        Text(title)
          .font(Font.theme.workspaceName)
          .foregroundStyle(kind == .failure ? Color.theme.danger : Color.theme.textMuted)
        Spacer(minLength: 0)
      }
      .padding(.vertical, 5)
      .padding(.horizontal, Theme.Space.step + Theme.Space.hair)

    case .normal, .dormant:
      SelectableRow(selected: selected, action: action, onHoverEnter: onHoverEnter) {
        HStack(spacing: Theme.Space.step) {
          if let leading {
            leading
          }
          fontResolver.text(title, base: Theme.Typography.workspaceName)
            .font(Font.theme.workspaceName)
            .foregroundStyle(labelColor)
            .lineLimit(1)
            .layoutPriority(1)
          if let detail, !detail.isEmpty {
            fontResolver.text(detail, base: Theme.Typography.meta)
              .font(Font.theme.meta)
              .foregroundStyle(detailIsFailure ? Color.theme.danger : Color.theme.textMuted)
              .lineLimit(1)
              .truncationMode(.tail)
          }
          Spacer(minLength: 0)
          if let trailing {
            trailing
          }
          if showsChevron {
            Text("›")
              .font(Font.theme.workspaceName)
              .foregroundStyle(Color.theme.textMuted)
          }
        }
      }
      .opacity(kind == .dormant && !selected ? Theme.Opacity.dormant : 1)

    case .createAction:
      SelectableRow(selected: selected, action: action, onHoverEnter: onHoverEnter) {
        fontResolver.text(title, base: Theme.Typography.workspaceName)
          .font(Font.theme.workspaceName)
          .foregroundStyle(Color.theme.accentPrimary)
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .overlay(
        RoundedRectangle(cornerRadius: Theme.Radius.row)
          .strokeBorder(
            Color.theme.createDashBorder,
            style: StrokeStyle(lineWidth: Theme.Stroke.hairline, dash: [4, 3]))
      )
      .padding(.top, Theme.Space.note)
    }
  }

  private var labelColor: Color {
    if selected { return Color.theme.textPrimary }
    return inherited ? Color.theme.textMuted : Color.theme.textSecondary
  }
}

#Preview("PaletteRow") {
  VStack(spacing: 0) {
    PaletteRow(title: "orbe-core", selected: true, detail: "~/dev/orbe")
    PaletteRow(title: "ghostty-fork", detail: "~/dev/ghostty")
    PaletteRow(title: "notes", detail: "~/notes")
    PaletteRow(title: "gemini (dormant)", kind: .dormant)
    PaletteRow(title: "No CLIs found", showsChevron: false, kind: .info)
    PaletteRow(title: "Unsupported audio file (take-07.aiff)", showsChevron: false, kind: .failure)
  }
  .padding(Theme.Space.note)
  .frame(width: 480)
  .background(Color.theme.bgBase)
  .padding(Theme.Space.phrase)
  .background(Color.theme.bgSunken)
}
