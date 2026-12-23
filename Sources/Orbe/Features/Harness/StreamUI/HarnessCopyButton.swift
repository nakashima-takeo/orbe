import SwiftUI

/// コピー直後の完了表示。続けてコピーすると表示時間を数え直す。
@MainActor
@Observable
final class HarnessCopyFeedback {
  private static let duration: Duration = .milliseconds(1_500)

  private(set) var isCopied = false
  @ObservationIgnored private var resetTask: Task<Void, Never>?

  func copy(_ text: String) {
    AppPasteboard.copy(text)
    resetTask?.cancel()
    isCopied = true
    resetTask = Task { [weak self] in
      try? await Task.sleep(for: Self.duration)
      guard !Task.isCancelled else { return }
      self?.reset()
    }
  }

  func reset() {
    resetTask?.cancel()
    resetTask = nil
    if isCopied { isCopied = false }
  }
}

/// 確定した回答の原文と、コピー完了の表示先。
@MainActor
struct HarnessResponseCopy: Equatable {
  let markdown: String
  let feedback: HarnessCopyFeedback

  func perform() { feedback.copy(markdown) }

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.feedback === rhs.feedback && lhs.markdown.utf8.elementsEqual(rhs.markdown.utf8)
  }
}

private struct HarnessResponseCopyKey: EnvironmentKey {
  static let defaultValue: HarnessResponseCopy? = nil
}

extension EnvironmentValues {
  var harnessResponseCopy: HarnessResponseCopy? {
    get { self[HarnessResponseCopyKey.self] }
    set { self[HarnessResponseCopyKey.self] = newValue }
  }
}

/// コピーボタン。完了は印の形と色の両方で示す。
struct HarnessCopyButton: View {
  enum Style {
    case bar
    case floating
    /// 回答用。文言はツールチップとアクセシビリティラベルだけに出す。
    case floatingIcon
  }

  let style: Style
  let isCopied: Bool
  let onCopy: () -> Void

  @Environment(\.localization) private var localization
  @Environment(\.harnessTextMetrics) private var textMetrics
  @State private var isHovering = false

  var body: some View {
    if style == .floatingIcon {
      button.help(label)
    } else {
      button
    }
  }

  private var label: String {
    if isCopied { return localization.string(.harnessMarkdownCopied) }
    return localization.string(
      style == .floatingIcon ? .harnessCopyResponse : .harnessMarkdownCopy)
  }

  private var button: some View {
    let isFloating = style != .bar
    let shape = RoundedRectangle(
      cornerRadius: textMetrics.length(Theme.Layout.harnessMdCopyButtonRadius))
    let foreground: Color =
      isCopied
      ? Color.theme.success
      : (isHovering ? Color.theme.textPrimary : Color.theme.textMuted)
    return Button(action: onCopy) {
      HStack(spacing: textMetrics.length(Theme.Layout.harnessMdCopyButtonGap)) {
        MarkGlyph(
          kind: isCopied ? .success : .copy,
          width: textMetrics.length(Theme.Layout.harnessMdCopyGlyphSize),
          color: foreground
        )
        if style != .floatingIcon {
          Text(verbatim: label)
            .font(textMetrics.font(Theme.Typography.harnessMdCopyButton))
            .foregroundStyle(foreground)
        }
      }
      .padding(.horizontal, textMetrics.length(Theme.Layout.harnessMdCopyButtonPadX))
      .padding(.vertical, textMetrics.length(Theme.Layout.harnessMdCopyButtonPadY))
      .background {
        if isFloating {
          shape.fill(Color.theme.bgBase)
            .overlay {
              if isHovering {
                shape.fill(Color.theme.surfaceInk.opacity(Theme.Opacity.harnessGhostHover))
              }
            }
        } else if isHovering {
          shape.fill(Color.theme.surfaceInk.opacity(Theme.Opacity.harnessGhostHover))
        }
      }
      .overlay {
        if isFloating {
          shape.strokeBorder(Color.theme.surface1, lineWidth: Theme.Stroke.hairline)
        }
      }
      .contentShape(shape)
    }
    .buttonStyle(.plain)
    .onHover { isHovering = $0 }
    .accessibilityLabel(label)
  }
}
