import SwiftUI

struct HarnessStashSaveButton: View {
  let action: () -> Void
  @Environment(\.localization) private var localization
  @State private var isHovered = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Layout.harnessComposerActionButtonRadius)
    Button(action: action) {
      MarkGlyph(
        kind: .stashSave, width: Theme.Layout.harnessStashActionGlyph,
        color: isHovered ? Color.theme.textPrimary : Color.theme.textSecondary
      )
      .frame(
        width: Theme.Layout.harnessComposerActionButtonSize,
        height: Theme.Layout.harnessComposerActionButtonSize
      )
      .background(
        shape.fill(
          isHovered ? Color.theme.harnessStashSaveBgHover : Color.theme.harnessStashSaveBg)
      )
      .overlay(
        shape.strokeBorder(
          isHovered
            ? Color.theme.harnessStashSaveBorderHover : Color.theme.harnessStashSaveBorder,
          lineWidth: Theme.Stroke.hairline)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(localization.string(.harnessStashSaveComposerHelp))
    .accessibilityLabel(localization.string(.harnessStashSaveComposer))
    .onHover { isHovered = $0 }
  }
}

struct HarnessComposerActionButton: View {
  let composer: HarnessComposerModel
  let stream: HarnessStreamModel
  @Environment(\.localization) private var localization
  @State private var isHovered = false

  var body: some View {
    if stream.canStop {
      stopButton
    } else {
      sendButton
    }
  }

  private var stopButton: some View {
    Button {
      stream.interruptConversation()
    } label: {
      HStack(spacing: Theme.Space.tick) {
        RoundedRectangle(cornerRadius: Theme.Layout.harnessComposerStopSquareRadius)
          .fill(Color.theme.danger)
          .frame(
            width: Theme.Layout.harnessComposerStopSquareSize,
            height: Theme.Layout.harnessComposerStopSquareSize
          )
        Text(localization.string(.harnessComposerStop))
          .font(Font.theme.harnessToolbarBadge)
          .foregroundStyle(Color.theme.danger)
      }
      .padding(.horizontal, Theme.Layout.harnessComposerStopPadX)
      .frame(height: Theme.Layout.harnessComposerActionButtonSize)
      .background(
        isHovered
          ? Color.theme.danger.opacity(Theme.Opacity.harnessStopHover) : Color.theme.tintRed
      )
      .overlay(
        RoundedRectangle(cornerRadius: Theme.Layout.harnessComposerActionButtonRadius)
          .strokeBorder(
            Color.theme.danger.opacity(Theme.Opacity.harnessStopBorder),
            lineWidth: Theme.Stroke.hairline)
      )
      .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessComposerActionButtonRadius))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(localization.string(.harnessComposerStopHelp))
    .onHover { isHovered = $0 }
  }

  private var sendButton: some View {
    let isReady = stream.canSubmit(
      hasText: composer.hasSubmittableText, text: composer.draft)
    return Button {
      stream.submitComposer()
    } label: {
      MarkGlyph(
        kind: .arrowUp,
        width: Theme.Layout.harnessComposerSendGlyphSize,
        color: isReady ? Color.theme.onAccent : Color.theme.harnessSendIdleFg
      )
      .frame(
        width: Theme.Layout.harnessComposerActionButtonSize,
        height: Theme.Layout.harnessComposerActionButtonSize
      )
      .background(
        isReady
          ? Color.theme.accentPrimary.opacity(isHovered ? Theme.Opacity.pressed : 1)
          : Color.theme.harnessSendIdleBg
      )
      .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessComposerActionButtonRadius))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(!isReady)
    .help(localization.string(.harnessComposerSendHelp))
    .accessibilityLabel(localization.string(.harnessComposerSendHelp))
    .onHover { isHovered = $0 }
  }
}

struct HarnessToolbarGhostChrome: ViewModifier {
  let isHovered: Bool
  var isOpen = false

  func body(content: Content) -> some View {
    let opacity: CGFloat =
      isOpen
      ? Theme.Opacity.harnessGhostOpen : (isHovered ? Theme.Opacity.harnessGhostHover : 0)
    content
      .padding(.horizontal, Theme.Layout.harnessComposerToolbarButtonPadX)
      .frame(height: Theme.Layout.harnessComposerToolbarButtonHeight)
      .background(Color.theme.surfaceInk.opacity(opacity))
      .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessComposerToolbarButtonRadius))
      .contentShape(Rectangle())
  }
}

struct HarnessToolbarAmberPill: View {
  let text: String
  let isOpen: Bool

  var body: some View {
    HStack(spacing: Theme.Space.tick) {
      MarkGlyph(
        kind: .warning, width: Theme.Layout.harnessLogGlyphSize, color: Color.theme.stateWaiting)
      Text(verbatim: text)
        .font(Font.theme.harnessToolbarPill)
        .foregroundStyle(Color.theme.stateWaiting)
    }
    .padding(.horizontal, Theme.Layout.harnessComposerToolbarButtonPadX)
    .frame(height: Theme.Layout.harnessComposerToolbarPillHeight)
    .background(Color.theme.surfaceInk.opacity(isOpen ? Theme.Opacity.harnessGhostOpen : 0))
    .background(Color.theme.harnessBannerWarningBg)
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Layout.harnessComposerToolbarButtonRadius)
        .strokeBorder(
          Color.theme.stateWaiting.opacity(Theme.Opacity.harnessDangerWarningBorder),
          lineWidth: Theme.Stroke.hairline)
    )
    .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessComposerToolbarButtonRadius))
  }
}
