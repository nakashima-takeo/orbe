import SwiftUI

struct UpdateToastView: View {
  static let cardWidth: CGFloat = 340
  static let estimatedCardHeight: CGFloat = 92
  static let linkHoverReservedTrailing: CGFloat =
    cardWidth + Theme.Space.bar + LinkHoverPlacement.inset
  static let linkHoverClearanceHeight: CGFloat =
    Theme.Space.bar + estimatedCardHeight + LinkHoverPlacement.inset
  let state: UpdateState
  @Environment(\.localization) private var l10n

  var body: some View {
    GlassPanel(level: .popup, cornerRadius: Theme.Radius.card) {
      HStack(alignment: .top, spacing: Theme.Space.beat - 1) {
        Text("↑")
          .font(Font.theme.label)
          .foregroundStyle(Color.theme.stateWaiting)
          .frame(width: 28, height: 28)
          .background(Circle().fill(Color.theme.tintWaiting))
          .overlay(
            Circle().strokeBorder(
              Color.theme.stateWaiting.opacity(0.4), lineWidth: Theme.Stroke.hairline))

        VStack(alignment: .leading, spacing: 0) {
          HStack(alignment: .firstTextBaseline, spacing: Theme.Space.step) {
            Text(l10n.string(.updateToastTitle))
              .font(Font.theme.labelStrong)
              .foregroundStyle(Color.theme.textPrimary)
              .lineLimit(1)
            Spacer(minLength: 0)
            Button {
              state.dismissToast()
            } label: {
              Text("✕")
                .font(Font.theme.label)
                .foregroundStyle(Color.theme.textMuted)
            }
            .buttonStyle(.plain)
          }
          subtitle
            .padding(.top, Theme.Space.hair + 1)
          HStack(spacing: Theme.Space.bar - 2) {
            Button {
              state.onRestartNow()
            } label: {
              Text(l10n.string(.updateRestartNow))
                .font(Font.theme.caption.weight(.semibold))
                .foregroundStyle(Color.theme.accentPrimary)
            }
            .buttonStyle(.plain)
            Button {
              state.onShowChanges()
            } label: {
              Text(l10n.string(.updateShowChanges))
                .font(Font.theme.caption.weight(.semibold))
                .foregroundStyle(Color.theme.textMuted)
            }
            .buttonStyle(.plain)
          }
          .padding(.top, Theme.Space.step + 1)
        }
      }
      .padding(.top, Theme.Space.beat + 1)
      .padding(.horizontal, Theme.Space.beat + 2)
      .padding(.bottom, Theme.Space.bar - 1)
      .frame(width: Self.cardWidth, alignment: .leading)
    }
  }

  private var subtitle: some View {
    let version = state.ready.map { "v\($0.version)" } ?? ""
    let tail = l10n.string(
      state.autoInstallOnQuit ? .updateToastAutoApply : .updateToastManualApply)
    return
      (Text(version).foregroundStyle(Color.theme.textSecondary)
      + Text(" — \(tail)").foregroundStyle(Color.theme.textMuted))
      .font(Font.theme.codeSmall)
      .lineLimit(1)
  }
}
