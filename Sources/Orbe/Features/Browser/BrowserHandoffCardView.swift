import AppKit
import Observation
import SwiftUI

/// 外部転送案内カードから `BrowserLayerView` への一方向コールバック束。
final class BrowserHandoffCardActions {
  var onOpenExternal: () -> Void = {}
  var onOpenInApp: () -> Void = {}
  var onToggleAlwaysExternal: () -> Void = {}
  var onReturnToUnderlyingPage: () -> Void = {}
  var onTapBackground: () -> Void = {}
}

/// 外部転送案内カードの表示凍結モデル（アニメーション付き閉鎖フェード中のみ閉鎖直前のカードを保持する）。
@Observable @MainActor
final class BrowserHandoffCardModel {
  var frozenState: BrowserHandoffState?
}

/// 外部ブラウザ自動転送時に本文領域へ表示するネイティブ案内カード。
/// WebKit を起動せず不透明度 100% の `Theme.Color.bgBase` 地に収め、再送・今回限り Orbe 内閲覧・ルール切替を提供する。
struct BrowserHandoffCardView: View {
  let model: BrowserHandoffCardModel
  let session: BrowserSession
  let localization: LocalizationStore
  let actions: BrowserHandoffCardActions

  var body: some View {
    Group {
      if let state = model.frozenState ?? session.activeHandoffState {
        let content = resolveContent(for: state)
        GeometryReader { proxy in
          let isNarrow = proxy.size.width < Theme.Layout.browserHandoffNarrowThreshold
          let outerPadX: CGFloat = isNarrow ? Theme.Space.bar : Theme.Space.phrase
          let cardPad: CGFloat = isNarrow ? Theme.Space.bar : Theme.Space.phrase

          ScrollView(.vertical) {
            handoffCard(content: content, cardPadding: cardPad)
              .padding(.horizontal, outerPadX)
              .padding(.vertical, Theme.Space.phrase)
              .frame(maxWidth: .infinity)
              .frame(minHeight: proxy.size.height, alignment: .center)
              .background(
                Color.theme.bgBase
                  .contentShape(Rectangle())
                  .onTapGesture(perform: actions.onTapBackground)
              )
          }
          .scrollIndicators(.never)
          .frame(width: proxy.size.width, height: proxy.size.height)
        }
      } else {
        Color.theme.bgBase
      }
    }
    .background(Color.theme.bgBase)
    .environment(\.localization, localization)
  }

  /// URL ボックス表示用に `user` / `password` を除去してから Bidi・制御文字を無害化する。
  static func sanitizedDisplayURL(_ url: URL) -> String {
    let stripped: String
    if var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
      components.user = nil
      components.password = nil
      stripped = components.string ?? url.absoluteString
    } else {
      stripped = url.absoluteString
    }
    return BrowserURLInput.sanitizeForDisplay(stripped)
  }

  private struct CardContent {
    let host: String
    let displayURL: String
    let isRuleEnabled: Bool
    let hasUnderlyingPage: Bool
    let copy: CardCopy
  }

  private func resolveContent(for state: BrowserHandoffState) -> CardContent {
    let isRuleEnabled = session.store.isExternalHandoffHost(state.host)
    let browserName = session.services.defaultExternalBrowserName()
    let copy = resolveCopy(state: state, isRuleEnabled: isRuleEnabled, browserName: browserName)
    return CardContent(
      host: BrowserURLInput.sanitizeForDisplay(state.host),
      displayURL: Self.sanitizedDisplayURL(state.url),
      isRuleEnabled: isRuleEnabled,
      hasUnderlyingPage: state.hasUnderlyingPage,
      copy: copy)
  }

  private func handoffCard(content: CardContent, cardPadding: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      badgePill(host: content.host)
        .padding(.bottom, Theme.Space.beat)

      Text(content.copy.title)
        .font(Font.theme.browserHandoffTitle)
        .foregroundStyle(Color.theme.textPrimary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, Theme.Space.step)

      Text(content.copy.description)
        .font(Font.theme.browserSidebarTab)
        .foregroundStyle(Color.theme.textSecondary)
        .lineSpacing(4)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, Theme.Space.beat)

      urlBox(content.displayURL)
        .padding(.bottom, Theme.Space.beat)

      ruleToggleRow(isRuleEnabled: content.isRuleEnabled)
        .padding(.bottom, Theme.Space.bar)

      actionButtons(
        primaryTitle: content.copy.primaryTitle,
        secondaryTitle: content.copy.secondaryTitle,
        hasUnderlyingPage: content.hasUnderlyingPage)
    }
    .padding(cardPadding)
    .frame(maxWidth: Theme.Layout.browserHandoffCardMaxWidth, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: Theme.Layout.browserHandoffCardRadius)
        .fill(Color.theme.browserHandoffCardBg)
    )
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Layout.browserHandoffCardRadius)
        .strokeBorder(Color.theme.browserHandoffCardBorder, lineWidth: Theme.Stroke.hairline)
    )
    .shadow(color: Color.black.opacity(0.20), radius: 18, x: 0, y: 8)
  }

  private func badgePill(host: String) -> some View {
    HStack(spacing: Theme.Space.note) {
      BrowserGlyphView(
        glyph: BrowserGlyphs.externalTransfer, size: 11, color: Color.theme.browserConsoleWarn)
      Text(localization.format(.browserHandoffBadge, host))
        .font(Font.theme.browserHandoffBadge)
        .foregroundStyle(Color.theme.browserConsoleWarn)
        .lineLimit(1)
        .truncationMode(.middle)
        .environment(\.layoutDirection, .leftToRight)
    }
    .padding(.horizontal, 9)
    .frame(height: 22)
    .background(Capsule().fill(Color.theme.browserHandoffBadgeBg))
  }

  private func urlBox(_ sanitizedURL: String) -> some View {
    Text(sanitizedURL)
      .font(Font.theme.browserConsoleLog)
      .foregroundStyle(Color.theme.textSecondary)
      .lineLimit(2)
      .truncationMode(.middle)
      .environment(\.layoutDirection, .leftToRight)
      .frame(maxWidth: .infinity, alignment: .leading)
      .textSelection(.enabled)
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
      .background(
        RoundedRectangle(cornerRadius: Theme.Radius.row)
          .fill(Color.theme.browserSunken)
      )
      .overlay(
        RoundedRectangle(cornerRadius: Theme.Radius.row)
          .strokeBorder(Color.theme.browserBarBorder, lineWidth: Theme.Stroke.hairline)
      )
  }

  private func ruleToggleRow(isRuleEnabled: Bool) -> some View {
    HStack(spacing: Theme.Space.beat) {
      VStack(alignment: .leading, spacing: 2) {
        Text(localization.string(.browserMoreAlwaysExternal))
          .font(Font.theme.browserPopoverTitle)
          .foregroundStyle(Color.theme.textPrimary)
          .lineLimit(2)
        Text(localization.string(.browserHandoffRuleSubtitle))
          .font(Font.theme.browserSidebarProfilePill)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      Spacer(minLength: Theme.Space.step)
      BrowserTogglePill(isOn: isRuleEnabled)
    }
    .padding(.horizontal, Theme.Space.beat)
    .padding(.vertical, 10)
    .background(
      RoundedRectangle(cornerRadius: Theme.Layout.browserHandoffRuleRadius)
        .fill(Color.theme.browserHandoffRuleFill)
    )
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Layout.browserHandoffRuleRadius)
        .strokeBorder(Color.theme.browserBarBorder, lineWidth: Theme.Stroke.hairline)
    )
    .contentShape(Rectangle())
    .onTapGesture(perform: actions.onToggleAlwaysExternal)
  }

  private func actionButtons(
    primaryTitle: String,
    secondaryTitle: String,
    hasUnderlyingPage: Bool
  ) -> some View {
    ViewThatFits(in: .horizontal) {
      VStack(alignment: .leading, spacing: Theme.Space.beat) {
        HStack(spacing: Theme.Space.step) {
          Spacer(minLength: 0)
          BrowserHandoffButton(
            title: secondaryTitle, isPrimary: false, fullWidth: false,
            action: actions.onOpenInApp
          )
          .fixedSize(horizontal: true, vertical: false)
          BrowserHandoffButton(
            title: primaryTitle, shortcut: "⌘⇧O", isPrimary: true, fullWidth: false,
            action: actions.onOpenExternal
          )
          .fixedSize(horizontal: true, vertical: false)
        }
        if hasUnderlyingPage {
          returnToPageButton(fullWidth: false)
        }
      }

      VStack(spacing: Theme.Space.step) {
        BrowserHandoffButton(
          title: primaryTitle, shortcut: "⌘⇧O", isPrimary: true, fullWidth: true,
          action: actions.onOpenExternal)
        BrowserHandoffButton(
          title: secondaryTitle, isPrimary: false, fullWidth: true,
          action: actions.onOpenInApp)
        if hasUnderlyingPage {
          returnToPageButton(fullWidth: true)
        }
      }
    }
  }

  private func returnToPageButton(fullWidth: Bool) -> some View {
    BrowserHandoffReturnButton(
      title: localization.string(.browserHandoffReturnToPage),
      fullWidth: fullWidth,
      action: actions.onReturnToUnderlyingPage)
  }

  private struct CardCopy {
    let title: String
    let description: String
    let primaryTitle: String
    let secondaryTitle: String
  }

  private func resolveCopy(
    state: BrowserHandoffState, isRuleEnabled: Bool, browserName: String?
  ) -> CardCopy {
    let primaryTitle =
      if let browserName {
        localization.format(.browserMoreOpenInNamedBrowser, browserName)
      } else {
        localization.string(.browserMoreOpenInExternalBrowser)
      }
    let secondaryTitle = localization.string(
      isRuleEnabled ? .browserHandoffOpenInAppOnce : .browserHandoffOpenInApp)

    if state.openedExternally {
      let title =
        if let browserName {
          localization.format(.browserHandoffTitleOpenedNamed, browserName)
        } else {
          localization.string(.browserHandoffTitleOpenedGeneric)
        }
      let desc = localization.string(
        isRuleEnabled ? .browserHandoffDescOpenedOn : .browserHandoffDescOpenedOff)
      return CardCopy(
        title: title, description: desc, primaryTitle: primaryTitle, secondaryTitle: secondaryTitle)
    }

    if isRuleEnabled {
      let title =
        if let browserName {
          localization.format(.browserHandoffTitleWaitingNamed, browserName)
        } else {
          localization.string(.browserHandoffTitleWaitingGeneric)
        }
      let desc =
        if let browserName {
          localization.format(.browserHandoffDescWaitingNamed, browserName)
        } else {
          localization.string(.browserHandoffDescWaitingGeneric)
        }
      return CardCopy(
        title: title, description: desc, primaryTitle: primaryTitle, secondaryTitle: secondaryTitle)
    }

    return CardCopy(
      title: localization.string(.browserHandoffTitleDisabled),
      description: localization.string(.browserHandoffDescDisabled),
      primaryTitle: primaryTitle,
      secondaryTitle: secondaryTitle)
  }
}

private struct BrowserHandoffButton: View {
  let title: String
  var shortcut: String?
  let isPrimary: Bool
  let fullWidth: Bool
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    HStack(spacing: Theme.Space.note) {
      Text(title)
        .font(isPrimary ? Font.theme.browserPopoverTitle : Font.theme.browserSidebarTab)
        .foregroundStyle(isPrimary ? Color.theme.onAccent : Color.theme.textPrimary)
        .lineLimit(1)
        .truncationMode(.tail)
      if let shortcut {
        Text(shortcut)
          .font(Font.theme.browserSidebarMeta)
          .foregroundStyle(isPrimary ? Color.theme.onAccent : Color.theme.textMuted)
          .lineLimit(1)
          .fixedSize()
          .padding(.horizontal, 5)
          .frame(height: 17)
          .background(
            RoundedRectangle(cornerRadius: Theme.Radius.sm)
              .fill(
                isPrimary
                  ? Color.theme.onAccent.opacity(0.18)
                  : Color.theme.surfaceInk.opacity(0.07))
          )
      }
    }
    .padding(.horizontal, 14)
    .frame(maxWidth: fullWidth ? .infinity : nil)
    .frame(height: Theme.Layout.browserHandoffButtonHeight)
    .background(
      RoundedRectangle(cornerRadius: Theme.Radius.row)
        .fill(backgroundColor)
    )
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .onTapGesture(perform: action)
  }

  private var backgroundColor: Color {
    if isPrimary {
      return Color.theme.accentPrimary.opacity(isHovered ? 0.90 : 1)
    }
    return Color.theme.surfaceInk.opacity(isHovered ? 0.12 : 0.07)
  }
}

private struct BrowserHandoffReturnButton: View {
  let title: String
  let fullWidth: Bool
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    HStack(spacing: Theme.Space.note) {
      BrowserGlyphView(
        glyph: BrowserGlyphs.back, size: 12,
        color: isHovered ? Color.theme.textPrimary : Color.theme.textMuted)
      Text(title)
        .font(Font.theme.browserSidebarAction)
        .foregroundStyle(isHovered ? Color.theme.textPrimary : Color.theme.textSecondary)
        .lineLimit(1)
      EditorKeyCap(content: .text("Esc"))
    }
    .padding(.horizontal, Theme.Space.step)
    .frame(maxWidth: fullWidth ? .infinity : nil)
    .frame(height: 28)
    .background(
      RoundedRectangle(cornerRadius: Theme.Radius.row)
        .fill(isHovered ? Color.theme.surfaceInk.opacity(0.07) : .clear)
    )
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .onTapGesture(perform: action)
  }
}

/// 外部転送案内カードの host。host 自身は first responder を奪わず、`BrowserLayerView` に焦点を残す。
final class BrowserHandoffCardHost: NSHostingView<BrowserHandoffCardView> {
  override var acceptsFirstResponder: Bool { false }
}
