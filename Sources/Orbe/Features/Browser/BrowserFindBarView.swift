import AppKit
import SwiftUI

/// ページ内検索バーから `BrowserLayerView` への一方向コールバック束。
final class BrowserFindBarActions {
  var canFocusInput: () -> Bool = { true }
  var onQueryChange: (String) -> Void = { _ in }
  var onNext: () -> Void = {}
  var onPrevious: () -> Void = {}
  var onClose: () -> Void = {}
}

/// `contentStage` 上端に配置されるインライン `⌘F` ページ内検索バー（高さ 32pt）。
struct BrowserFindBarView: View {
  let controller: BrowserFindController
  let localization: LocalizationStore
  let actions: BrowserFindBarActions

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: Theme.Space.step) {
        BrowserGlyphView(glyph: BrowserGlyphs.find, size: 12, color: Color.theme.textMuted)

        BrowserInlineTextField(
          text: Binding(
            get: { controller.query },
            set: { actions.onQueryChange($0) }
          ),
          placeholder: localization.string(.browserFindPlaceholder),
          font: Theme.Typography.browserURL,
          focusToken: controller.focusToken,
          selectAllOnFocus: true,
          ignoresKeyRepeatOnCommit: false,
          canFocus: actions.canFocusInput,
          onFocusChange: { controller.isInputFocused = $0 },
          onCommit: { _ in
            actions.onNext()
            return false
          },
          onShiftCommit: { _ in
            actions.onPrevious()
            return false
          },
          onCancel: actions.onClose
        )
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

        matchCountLabel

        HStack(spacing: 2) {
          BrowserFindIconButton(
            glyph: BrowserGlyphs.back,
            isEnabled: controller.totalMatches > 0,
            tooltip: localization.string(.browserFindPreviousTooltip),
            action: actions.onPrevious)
          BrowserFindIconButton(
            glyph: BrowserGlyphs.forward,
            isEnabled: controller.totalMatches > 0,
            tooltip: localization.string(.browserFindNextTooltip),
            action: actions.onNext)
          BrowserFindIconButton(
            glyph: BrowserGlyphs.close,
            isEnabled: true,
            tooltip: localization.string(.browserFindCloseTooltip),
            action: actions.onClose)
        }
      }
      .padding(.horizontal, 10)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.theme.browserSunken)

      Rectangle()
        .fill(Color.theme.accentPrimary.opacity(0.45))
        .frame(height: Theme.Stroke.hairline)
    }
    .frame(height: Theme.Layout.browserFindBarHeight)
    .background(Color.theme.bgBase)
    .environment(\.localization, localization)
  }

  @ViewBuilder
  private var matchCountLabel: some View {
    if !controller.query.isEmpty {
      if controller.totalMatches > 0 {
        let totalText =
          controller.isTruncated ? "\(controller.totalMatches)+" : "\(controller.totalMatches)"
        Text("\(controller.displayCurrentNumber) / \(totalText)")
          .font(Font.theme.browserSidebarProfilePill)
          .foregroundStyle(Color.theme.textMuted)
          .monospacedDigit()
          .fixedSize()
      } else if controller.hasSettledResult {
        Text(localization.string(.browserFindNoMatch))
          .font(Font.theme.browserSidebarProfilePill)
          .foregroundStyle(Color.theme.danger)
          .fixedSize()
      }
    }
  }
}

private struct BrowserFindIconButton: View {
  let glyph: BrowserGlyphs.Glyph
  let isEnabled: Bool
  let tooltip: String
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    BrowserGlyphView(
      glyph: glyph, size: 11,
      color: isHovered && isEnabled ? Color.theme.textPrimary : Color.theme.textSecondary
    )
    .frame(width: 22, height: 22)
    .background(
      RoundedRectangle(cornerRadius: Theme.Radius.sm)
        .fill(isHovered && isEnabled ? Color.theme.surfaceInk.opacity(0.09) : .clear)
    )
    .opacity(isEnabled ? 1 : Theme.Opacity.browserButtonDisabled)
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .onTapGesture {
      guard isEnabled else { return }
      action()
    }
    .help(tooltip)
  }
}

/// ページ内検索バーの host。host 自身は first responder を奪わず、子孫の入力欄のみフォーカスを受ける。
final class BrowserFindBarHost: NSHostingView<BrowserFindBarView> {
  override var acceptsFirstResponder: Bool { false }
}
