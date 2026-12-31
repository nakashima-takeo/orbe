import SwiftUI

struct HarnessSendNowButton: View {
  let isSentByReturn: Bool
  let action: () -> Void

  @Environment(\.localization) private var localization
  @State private var isHovered = false

  var body: some View {
    let foreground = foreground
    Button(action: action) {
      HStack(spacing: Theme.Layout.harnessQueueButtonGap) {
        Text(localization.string(.harnessComposerSendNow))
          .font(Font.theme.harnessQueueButton)
          .foregroundStyle(foreground)
        if isSentByReturn {
          MarkGlyph(
            kind: .returnKey, width: Theme.Layout.harnessQueueReturnGlyph, color: foreground)
        }
      }
      .harnessQueueButtonSurface(fill: fill, padX: Theme.Layout.harnessQueueButtonPadX)
    }
    .buttonStyle(.plain)
    .fixedSize()
    .onHover { isHovered = $0 }
  }

  private var foreground: Color {
    if isSentByReturn {
      return isHovered ? Color.theme.onAccent : Color.theme.harnessSendIdleFg
    }
    return isHovered ? Color.theme.textPrimary : Color.theme.textSecondary
  }

  private var fill: Color {
    if isSentByReturn {
      return isHovered ? Color.theme.accentPrimary : Color.theme.harnessSendIdleBg
    }
    return Color.theme.surfaceInk.opacity(isHovered ? Theme.Opacity.harnessGhostHover : 0)
  }
}

extension View {
  func harnessQueueButtonSurface(fill: Color, padX: CGFloat) -> some View {
    padding(.horizontal, padX)
      .frame(height: Theme.Layout.harnessQueueButtonHeight)
      .background(RoundedRectangle(cornerRadius: Theme.Layout.harnessQueueButtonRadius).fill(fill))
      .contentShape(Rectangle())
  }
}
