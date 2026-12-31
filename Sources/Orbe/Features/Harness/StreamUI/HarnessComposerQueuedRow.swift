import SwiftUI

struct HarnessComposerQueuedRow: View {
  let stream: HarnessStreamModel
  let isTopEdge: Bool
  let isBottomEdge: Bool

  @Environment(\.localization) private var localization

  var body: some View {
    let inputs = stream.queuedHumanInputs
    let next = stream.nextSendableQueuedInput
    HStack(spacing: Theme.Space.step) {
      Text(localization.format(.harnessComposerQueuedHeader, inputs.count))
        .font(Font.theme.harnessLogAction)
        .foregroundStyle(Color.theme.textMuted)
        .fixedSize()
      if let shown = next ?? inputs.first {
        HarnessQueuedInputText(
          shown: shown.shown, font: Theme.Typography.harnessToolbar,
          commandFont: Theme.Typography.harnessToolbarMono
        )
        .foregroundStyle(Color.theme.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      if inputs.count > 1 {
        HarnessQueuedMoreButton(
          count: inputs.count - 1, isOpen: stream.activePopoverKind == .queue,
          action: stream.openQueuePopover)
      }
      if let next {
        HarnessSendNowButton(isSentByReturn: stream.sendsQueuedInputByReturn) {
          stream.sendNow(next.id)
        }
      }
    }
    .padding(.leading, Theme.Layout.harnessComposerQueuedPadLeading)
    .padding(.trailing, Theme.Layout.harnessComposerQueuedPadTrailing)
    .frame(height: Theme.Layout.harnessComposerQueuedHeight)
    .background(Color.theme.bgSunken)
    .overlay(alignment: .bottom) {
      if !isBottomEdge {
        Rectangle()
          .fill(Color.theme.surface1)
          .frame(height: Theme.Stroke.hairline)
      }
    }
    .clipShape(HarnessComposerCardTopShape(isRounded: isTopEdge, isBottomRounded: isBottomEdge))
  }
}

struct HarnessQueuedInputText: View {
  let shown: String
  let font: NSFont
  let commandFont: NSFont

  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    text.lineLimit(1).truncationMode(.tail)
  }

  private var text: Text {
    let title = HarnessTextSanitizer.sanitizeTitle(
      shown, limit: HarnessTextSanitizer.defaultTitleLimit)
    guard let command = HarnessSlashInput(title) else { return plain(title) }
    let name = "/\(command.name)"
    return Text(verbatim: name).font(Font(commandFont as CTFont))
      .foregroundStyle(Color.theme.accentBright)
      + plain(String(title.dropFirst(name.count)))
  }

  private func plain(_ text: String) -> Text {
    fontResolver.text(text, base: font).font(Font(font as CTFont))
  }
}

private struct HarnessQueuedMoreButton: View {
  let count: Int
  let isOpen: Bool
  let action: () -> Void

  @Environment(\.localization) private var localization
  @State private var isHovered = false

  var body: some View {
    let isActive = isOpen || isHovered
    let foreground = isActive ? Color.theme.textPrimary : Color.theme.textMuted
    Button(action: action) {
      HStack(spacing: Theme.Layout.harnessQueueButtonGap) {
        Text(localization.format(.harnessComposerQueuedMore, count))
          .font(Font.theme.harnessLogAction)
          .foregroundStyle(foreground)
        MarkGlyph(
          kind: .chevronRight, width: Theme.Layout.harnessQueueMoreGlyph,
          lineWidth: Theme.Layout.harnessQueueMoreGlyphStroke, color: foreground)
      }
      .harnessQueueButtonSurface(
        fill: Color.theme.surfaceInk.opacity(isActive ? Theme.Opacity.harnessGhostHover : 0),
        padX: Theme.Layout.harnessQueueMoreButtonPadX)
    }
    .buttonStyle(.plain)
    .fixedSize()
    .onHover { isHovered = $0 }
  }
}
