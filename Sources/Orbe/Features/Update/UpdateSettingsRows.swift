import SwiftUI

enum UpdateLastCheckText {
  static func string(_ date: Date?, _ l10n: LocalizationStore) -> String {
    guard let date else { return l10n.string(.updateLastCheckedNever) }
    if Date().timeIntervalSince(date) < 60 {
      return l10n.format(.updateLastChecked, l10n.string(.relativeJustNow))
    }
    let formatter = DateFormatter()
    formatter.locale = l10n.language.dateLocale
    formatter.dateStyle = .short
    formatter.timeStyle = .short
    formatter.doesRelativeDateFormatting = true
    return l10n.format(.updateLastChecked, formatter.string(from: date))
  }
}

enum UpdateIdleAppearance: Equatable {
  case notChecked
  case checkDisabled

  static func resolve(_ availability: UpdateState.CheckAvailability) -> UpdateIdleAppearance {
    availability == .unavailable ? .checkDisabled : .notChecked
  }

  var label: L10nKey {
    switch self {
    case .notChecked: return .updateStateNotChecked
    case .checkDisabled: return .updateStateCheckDisabled
    }
  }

  var border: Color {
    switch self {
    case .notChecked: return Color.theme.stateIdle.opacity(0.24)
    case .checkDisabled: return Color.theme.surface1
    }
  }
}

struct UpdateStatusCardRow: View {
  let state: UpdateState
  @Environment(\.localization) private var l10n

  var body: some View {
    card
      .padding(.vertical, Theme.Space.hair)
  }

  @ViewBuilder private var card: some View {
    switch state.phase {
    case .checking:
      shell(border: Color.theme.surface1) {
        HStack(spacing: Theme.Space.step + 1) {
          StatusGlyphView(kind: .working, size: 10)
          Text(l10n.string(.updateStateChecking))
            .font(Font.theme.label)
            .foregroundStyle(Color.theme.textPrimary)
          Spacer(minLength: 0)
        }
      }
    case .downloading(let received, let total):
      shell(border: Color.theme.stateWorking.opacity(0.26)) {
        VStack(alignment: .leading, spacing: Theme.Space.step + 1) {
          HStack(spacing: Theme.Space.step + 1) {
            dot(Color.theme.stateWorking)
            Text(l10n.format(.updateStateDownloading, "v\(state.downloadVersion ?? "")"))
              .font(Font.theme.label)
              .foregroundStyle(Color.theme.textPrimary)
            Spacer(minLength: 0)
            Text("\(UpdateByteText.string(received)) / \(UpdateByteText.string(total))")
              .font(Font.theme.meta)
              .foregroundStyle(Color.theme.textMuted)
          }
          GeometryReader { geo in
            Capsule().fill(Color.theme.surface2)
              .overlay(alignment: .leading) {
                Capsule()
                  .fill(Color.theme.stateWorking)
                  .frame(width: total > 0 ? geo.size.width * Double(received) / Double(total) : 0)
              }
          }
          .frame(height: 4)
        }
      }
    case .failed:
      shell(border: Color.theme.danger.opacity(0.28)) {
        HStack(alignment: .center, spacing: Theme.Space.step + 1) {
          dot(Color.theme.danger)
          VStack(alignment: .leading, spacing: Theme.Space.hair) {
            Text(l10n.string(.updateStateFailedTitle))
              .font(Font.theme.label)
              .foregroundStyle(Color.theme.textPrimary)
            Text(l10n.string(.updateStateFailedHint))
              .font(Font.theme.meta)
              .foregroundStyle(Color.theme.textMuted)
          }
          Spacer(minLength: 0)
          Button(l10n.string(.updateRetry)) { state.onCheckNow() }
            .buttonStyle(DSSecondaryButtonStyle())
            .disabled(!state.canCheckNow)
        }
      }
    case .readyToRestart:
      shell(fill: Color.theme.tintWaiting, border: Color.theme.stateWaiting.opacity(0.3)) {
        VStack(alignment: .leading, spacing: Theme.Space.note) {
          HStack(spacing: Theme.Space.step) {
            dot(Color.theme.stateWaiting)
            Text(l10n.format(.updateStateWaiting, "v\(state.ready?.version ?? "")"))
              .font(Font.theme.labelStrong)
              .foregroundStyle(Color.theme.textPrimary)
            Spacer(minLength: 0)
            Button(l10n.string(.updateRestartNow)) { state.onRestartNow() }
              .buttonStyle(DSPrimaryButtonStyle())
          }
          HStack(spacing: Theme.Space.tick) {
            Text(
              l10n.string(
                state.autoInstallOnQuit ? .updateWaitingApplyOnQuit : .updateWaitingApplyManual)
                + " ·"
            )
            .foregroundStyle(Color.theme.textMuted)
            Button {
              state.onShowChanges()
            } label: {
              Text(l10n.string(.updateShowChanges))
                .foregroundStyle(Color.theme.accentPrimary)
            }
            .buttonStyle(.plain)
          }
          .font(Font.theme.meta)
        }
      }
    case .idle:
      shell(border: idleAppearance.border) {
        HStack(spacing: Theme.Space.step + 1) {
          idleGlyph(idleAppearance)
          Text(l10n.string(idleAppearance.label))
            .font(Font.theme.label)
            .foregroundStyle(Color.theme.textPrimary)
          Spacer(minLength: 0)
          if idleAppearance == .notChecked {
            (Text("v\(state.currentVersion)").foregroundStyle(Color.theme.textSecondary)
              + Text(" · " + UpdateLastCheckText.string(state.lastCheck, l10n))
              .foregroundStyle(Color.theme.textMuted))
              .font(Font.theme.meta)
          }
        }
      }
    case .upToDate:
      shell(border: Color.theme.success.opacity(0.24)) {
        HStack(spacing: Theme.Space.step + 1) {
          Text("✓")
            .font(Font.theme.caption)
            .foregroundStyle(Color.theme.success)
          Text(l10n.string(.updateStateUpToDate))
            .font(Font.theme.label)
            .foregroundStyle(Color.theme.textPrimary)
          Spacer(minLength: 0)
          (Text("v\(state.currentVersion)").foregroundStyle(Color.theme.textSecondary)
            + Text(" · " + UpdateLastCheckText.string(state.lastCheck, l10n))
            .foregroundStyle(Color.theme.textMuted))
            .font(Font.theme.meta)
        }
      }
    }
  }

  private var idleAppearance: UpdateIdleAppearance { .resolve(state.checkAvailability) }

  @ViewBuilder private func idleGlyph(_ appearance: UpdateIdleAppearance) -> some View {
    switch appearance {
    case .notChecked:
      dot(Color.theme.stateIdle)
    case .checkDisabled:
      Image(systemName: "minus.circle")
        .font(.system(size: 8))
        .frame(width: 8, height: 8)
        .foregroundStyle(Color.theme.textMuted)
    }
  }

  private func dot(_ color: Color) -> some View {
    Circle().fill(color).frame(width: 8, height: 8)
  }

  private func shell(
    fill: Color = Color.theme.bgSunken, border: Color, @ViewBuilder content: () -> some View
  ) -> some View {
    content()
      .padding(.vertical, Theme.Space.beat)
      .padding(.horizontal, Theme.Space.beat + 2)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(fill))
      .overlay(
        RoundedRectangle(cornerRadius: Theme.Radius.md)
          .strokeBorder(border, lineWidth: Theme.Stroke.hairline))
  }
}

struct UpdateVersionRow: View {
  let state: UpdateState
  @Environment(\.localization) private var l10n

  var body: some View {
    HStack(alignment: .center) {
      VStack(alignment: .leading, spacing: Theme.Space.hair) {
        Text(l10n.string(.updateCurrentVersion))
          .font(Font.theme.body)
          .foregroundStyle(Color.theme.textSecondary)
        Text(UpdateLastCheckText.string(state.lastCheck, l10n))
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
      }
      Spacer(minLength: 0)
      Text("v\(state.currentVersion)")
        .font(Font.theme.code)
        .foregroundStyle(Color.theme.textPrimary)
    }
    .padding(.vertical, Theme.Space.note)
  }
}

struct UpdateToggleRow: View {
  let title: String
  let subtitle: String
  let isOn: Bool

  var body: some View {
    HStack(alignment: .center) {
      VStack(alignment: .leading, spacing: Theme.Space.hair) {
        Text(title)
          .font(Font.theme.body)
          .foregroundStyle(Color.theme.textSecondary)
        Text(subtitle)
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
      }
      Spacer(minLength: 0)
      Capsule()
        .fill(isOn ? Color.theme.stateDone : Color.theme.surface2)
        .frame(width: 32, height: 19)
        .overlay(alignment: isOn ? .trailing : .leading) {
          Circle()
            .fill(Color.theme.bgBase)
            .frame(width: 15, height: 15)
            .padding(2)
        }
    }
    .padding(.vertical, Theme.Space.note)
  }
}

enum UpdateCheckNowAppearance: Equatable {
  case actionable
  case checking
  case dimmed

  static func resolve(_ state: UpdateState) -> UpdateCheckNowAppearance {
    if case .checking = state.phase { return .checking }
    switch state.checkAvailability {
    case .available:
      return .actionable
    case .busy:
      switch state.phase {
      case .downloading, .readyToRestart: return .dimmed
      case .idle, .checking, .upToDate, .failed: return .checking
      }
    case .unavailable:
      return .dimmed
    }
  }
}

struct UpdateCheckNowRow: View {
  let state: UpdateState
  @Environment(\.localization) private var l10n

  private var appearance: UpdateCheckNowAppearance { .resolve(state) }

  private var dimmed: Bool { appearance == .dimmed }

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      if appearance == .checking {
        StatusGlyphView(kind: .working, size: 10)
        Text(l10n.string(.updateStateChecking))
          .font(Font.theme.caption)
          .foregroundStyle(Color.theme.textMuted)
      } else {
        Text(l10n.string(.updateCheckNow))
          .font(Font.theme.caption)
          .foregroundStyle(Color.theme.textSecondary)
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, Theme.Space.step - 1)
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.row)
        .strokeBorder(Color.theme.surface2, lineWidth: Theme.Stroke.hairline)
    )
    .opacity(dimmed ? Theme.Opacity.disabled : 1)
    .padding(.vertical, Theme.Space.tick)
  }
}
