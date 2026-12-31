import SwiftUI

struct HarnessComposerRewindStrip: View {
  let selection: HarnessRewindSelection
  let stream: HarnessStreamModel

  @Environment(\.localization) private var localization

  private enum Status {
    case selecting(stepsBack: Int)
    case unavailable
    case failed(HarnessAgentKind)
  }

  private var status: Status {
    if selection.hasFailed { return .failed(selection.settings.kind) }
    return selection.isRestorable ? .selecting(stepsBack: selection.stepsBack) : .unavailable
  }

  var body: some View {
    HStack(spacing: Theme.Layout.harnessRewindStripGap) {
      Text(verbatim: title)
        .font(Font.theme.harnessRewindTitle)
        .foregroundStyle(titleColor)
        .fixedSize()
        .layoutPriority(1)
      Text(localization.string(noteKey))
        .font(Font.theme.harnessToolbar)
        .foregroundStyle(Color.theme.textMuted)
        .truncationMode(.tail)
      Spacer(minLength: 0)
      HarnessRewindStripButton(
        keyLabel: "↑", titleKey: .harnessRewindEarlier
      ) { stream.stepRewind(.previous) }
      HarnessRewindStripButton(
        keyLabel: "esc", titleKey: .harnessRewindRestore
      ) { stream.cancelRewind() }
    }
    .lineLimit(1)
    .padding(.leading, Theme.Layout.harnessRewindStripPadLeading)
    .padding(.trailing, Theme.Layout.harnessRewindStripPadTrailing)
    .frame(height: Theme.Layout.harnessRewindStripHeight - Theme.Stroke.hairline)
    .background(Color.theme.harnessRewindStripBg)
    .clipShape(HarnessComposerCardTopShape())
    .padding(.bottom, Theme.Stroke.hairline)
    .overlay(alignment: .bottom) {
      Rectangle()
        .fill(Color.theme.surface1)
        .frame(height: Theme.Stroke.hairline)
    }
  }

  private var title: String {
    switch status {
    case .selecting(let stepsBack):
      localization.format(.harnessRewindSelecting, stepsBack)
    case .unavailable:
      localization.string(.harnessRewindUnavailable)
    case .failed(let kind):
      localization.format(.harnessRewindFailed, kind.rawValue)
    }
  }

  private var titleColor: Color {
    switch status {
    case .selecting: Color.theme.textPrimary
    case .unavailable: Color.theme.textSecondary
    case .failed: Color.theme.danger
    }
  }

  private var noteKey: L10nKey {
    switch status {
    case .selecting: .harnessRewindSelectingNote
    case .unavailable: .harnessRewindUnavailableNote
    case .failed: .harnessRewindFailedNote
    }
  }
}

private struct HarnessRewindStripButton: View {
  let keyLabel: String
  let titleKey: L10nKey
  let action: () -> Void

  @Environment(\.localization) private var localization
  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: Theme.Space.tick) {
        Text(verbatim: keyLabel)
          .foregroundStyle(isHovered ? Color.theme.textPrimary : Color.theme.textSecondary)
        Text(localization.string(titleKey))
          .foregroundStyle(isHovered ? Color.theme.textPrimary : Color.theme.textMuted)
      }
      .font(Font.theme.harnessToolbar)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .fixedSize()
    .onHover { isHovered = $0 }
  }
}
