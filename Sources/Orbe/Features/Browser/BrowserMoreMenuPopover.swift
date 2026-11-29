import SwiftUI

/// `⋯` 4 ブロックメニューから `BrowserLayerView` への一方向コールバック束。
final class BrowserMoreMenuActions {
  var onZoomOut: () -> Void = {}
  var onZoomReset: () -> Void = {}
  var onZoomIn: () -> Void = {}
  var onCopyURL: () -> Void = {}
  var onFindInPage: () -> Void = {}
  var onTogglePin: () -> Void = {}
  var onPrint: () -> Void = {}
  var onClearSiteData: () -> Void = {}
  var onOpenExternal: () -> Void = {}
  var onOpenDownloads: () -> Void = {}
  var onOpenSettings: () -> Void = {}
}

/// ツールバー右端 `⋯` ボタンから開く 4 ブロック構成のビュー内メニュー。
/// 1) サイト見出し＋表示倍率  2) ページ操作  3) このサイトの設定  4) ブラウザユーティリティ。
struct BrowserMoreMenuPopover: View {
  let session: BrowserSession
  let localization: LocalizationStore
  let actions: BrowserMoreMenuActions
  @Environment(\.chromeFontResolver) private var fontResolver

  private var store: BrowserStore { session.store }

  var body: some View {
    let activeURL = session.activeHTTPURL
    let hasPage = activeURL != nil
    let activeTab = store.activeTab
    let activeProfile = session.activeProfileId.flatMap { store.profile(id: $0) }
    let hostLabel =
      session.activeSiteHostKey ?? localization.string(.browserNewTabTitle)
    let zoomPercent = session.activeZoomPercent
    let activeDownloadsCount = session.downloadManager.activeDownloads.count

    VStack(alignment: .leading, spacing: 0) {
      siteIdentityHeader(host: hostLabel, profile: activeProfile)
      zoomRow(zoomPercent: zoomPercent, isEnabled: hasPage)
      dividerLine

      pageActionRows(hasPage: hasPage, activeTab: activeTab)
      dividerLine

      sectionLabel(localization.string(.browserMoreSiteSection))
      siteSettingRows(hasPage: hasPage)
      dividerLine

      utilityRows(activeDownloadsCount: activeDownloadsCount)
    }
    .padding(Theme.Space.note)
  }

  private func siteIdentityHeader(host: String, profile: BrowserProfile?) -> some View {
    HStack(spacing: Theme.Layout.browserSidebarHeaderGap) {
      if let profile {
        Circle()
          .fill(profile.color.themeColor)
          .frame(width: Theme.Layout.browserSidebarDot, height: Theme.Layout.browserSidebarDot)
      }
      fontResolver.text(host, base: Theme.Typography.browserURL)
        .font(Font.theme.browserSidebarProfilePill)
        .foregroundStyle(Color.theme.textPrimary)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: Theme.Space.tick)
      if let profile {
        fontResolver.text(profile.name, base: Theme.Typography.browserSidebarMeta)
          .font(Font.theme.browserSidebarMeta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
      }
    }
    .padding(.horizontal, 9)
    .padding(.top, 5)
    .padding(.bottom, 4)
  }

  private func zoomRow(zoomPercent: Int, isEnabled: Bool) -> some View {
    HStack(spacing: Theme.Space.step) {
      Text(localization.string(.browserMoreZoomLabel))
        .font(Font.theme.browserSidebarAction)
        .foregroundStyle(Color.theme.textSecondary)
      Spacer(minLength: 0)
      HStack(spacing: 0) {
        BrowserZoomSegmentButton(
          isEnabled: isEnabled && zoomPercent > BrowserZoom.minPercent,
          tooltip: localization.string(.browserMoreZoomOutTooltip),
          action: actions.onZoomOut
        ) {
          BrowserGlyphView(
            glyph: BrowserGlyphs.minus, size: 11, color: Color.theme.textSecondary)
        }
        BrowserZoomSegmentButton(
          minWidth: 44,
          isEnabled: isEnabled,
          tooltip: localization.string(.browserMoreZoomResetTooltip),
          action: actions.onZoomReset
        ) {
          Text("\(zoomPercent)%")
            .font(Font.theme.browserZoomValue)
            .foregroundStyle(Color.theme.textPrimary)
        }
        BrowserZoomSegmentButton(
          isEnabled: isEnabled && zoomPercent < BrowserZoom.maxPercent,
          tooltip: localization.string(.browserMoreZoomInTooltip),
          action: actions.onZoomIn
        ) {
          BrowserGlyphView(
            glyph: BrowserGlyphs.plus, size: 11, color: Color.theme.textSecondary)
        }
      }
      .padding(2)
      .background(
        RoundedRectangle(cornerRadius: Theme.Layout.browserIconButtonRadius)
          .fill(Color.theme.browserSunken)
      )
      .overlay(
        RoundedRectangle(cornerRadius: Theme.Layout.browserIconButtonRadius)
          .strokeBorder(Color.theme.surfaceInk.opacity(0.06), lineWidth: Theme.Stroke.hairline)
      )
      .opacity(isEnabled ? 1 : Theme.Opacity.browserButtonDisabled)
    }
    .padding(.horizontal, 9)
    .padding(.top, 4)
    .padding(.bottom, 7)
  }

  @ViewBuilder
  private func pageActionRows(hasPage: Bool, activeTab: BrowserTab?) -> some View {
    BrowserMoreActionRow(
      glyph: BrowserGlyphs.copy,
      title: localization.string(.browserMoreCopyURL),
      shortcut: "⌘⇧C",
      isEnabled: hasPage,
      action: actions.onCopyURL)

    BrowserMoreActionRow(
      glyph: BrowserGlyphs.find,
      title: localization.string(.browserMoreFindInPage),
      shortcut: "⌘F",
      isEnabled: hasPage,
      action: actions.onFindInPage)

    let pinState = resolvePinState(activeTab: activeTab, hasPage: hasPage)
    BrowserMoreActionRow(
      glyph: BrowserGlyphs.pin,
      title: localization.string(pinState.titleKey),
      isEnabled: pinState.isEnabled,
      action: actions.onTogglePin)

    BrowserMoreActionRow(
      glyph: BrowserGlyphs.print,
      title: localization.string(.browserMorePrint),
      shortcut: "⌘P",
      isEnabled: hasPage,
      action: actions.onPrint)
  }

  @ViewBuilder
  private func siteSettingRows(hasPage: Bool) -> some View {
    BrowserMoreActionRow(
      glyph: BrowserGlyphs.trash,
      title: localization.string(.browserMoreClearSiteData),
      subtitle: localization.string(.browserMoreClearSiteDataNote),
      isDanger: true,
      isEnabled: hasPage,
      action: actions.onClearSiteData)

    let externalTitle: String =
      if let browserName = session.services.defaultExternalBrowserName() {
        localization.format(.browserMoreOpenInNamedBrowser, browserName)
      } else {
        localization.string(.browserMoreOpenInExternalBrowser)
      }
    BrowserMoreActionRow(
      glyph: BrowserGlyphs.external,
      title: externalTitle,
      shortcut: "⌘⇧O",
      isEnabled: hasPage,
      action: actions.onOpenExternal)
  }

  @ViewBuilder
  private func utilityRows(activeDownloadsCount: Int) -> some View {
    BrowserMoreActionRow(
      glyph: BrowserGlyphs.download,
      title: localization.string(.browserMoreDownloads),
      badgeCount: activeDownloadsCount > 0 ? activeDownloadsCount : nil,
      shortcut: "⌘J",
      isEnabled: true,
      action: actions.onOpenDownloads)

    BrowserMoreActionRow(
      glyph: BrowserGlyphs.settings,
      title: localization.string(.browserMoreSettings),
      shortcut: "⌘,",
      isEnabled: true,
      action: actions.onOpenSettings)
  }

  private func resolvePinState(activeTab: BrowserTab?, hasPage: Bool)
    -> (titleKey: L10nKey, isEnabled: Bool)
  {
    guard let activeTab, hasPage else {
      return (.browserMorePin, false)
    }
    switch activeTab.section {
    case .favorite:
      return (.browserMoreAlreadyFavorite, false)
    case .pinned:
      return (.browserMoreUnpin, true)
    case .today:
      return (.browserMorePin, true)
    }
  }

  private func sectionLabel(_ title: String) -> some View {
    Text(title)
      .font(Font.theme.browserPopoverSection)
      .foregroundStyle(Color.theme.textMuted)
      .padding(.horizontal, 9)
      .padding(.top, 5)
      .padding(.bottom, 3)
  }

  private var dividerLine: some View {
    Rectangle()
      .fill(Color.theme.browserBarBorder)
      .frame(height: Theme.Stroke.hairline)
      .padding(.horizontal, Theme.Space.note)
      .padding(.vertical, Theme.Space.tick)
  }
}

private struct BrowserZoomSegmentButton<Content: View>: View {
  var minWidth: CGFloat = 26
  let isEnabled: Bool
  let tooltip: String
  let action: () -> Void
  @ViewBuilder let content: () -> Content
  @State private var isHovered = false

  var body: some View {
    content()
      .frame(minWidth: minWidth, minHeight: 22, maxHeight: 22)
      .padding(.horizontal, 4)
      .background(
        RoundedRectangle(cornerRadius: 5)
          .fill(isHovered && isEnabled ? Color.theme.surfaceInk.opacity(0.10) : .clear)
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

private struct BrowserMoreActionRow: View {
  let glyph: BrowserGlyphs.Glyph
  let title: String
  var subtitle: String?
  var badgeCount: Int?
  var shortcut: String?
  var isDanger = false
  let isEnabled: Bool
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    HStack(spacing: 9) {
      BrowserGlyphView(glyph: glyph, size: 13, color: iconColor)
      VStack(alignment: .leading, spacing: 1) {
        Text(title)
          .font(Font.theme.browserSidebarTab)
          .foregroundStyle(titleColor)
          .lineLimit(1)
          .truncationMode(.tail)
        if let subtitle {
          Text(subtitle)
            .font(Font.theme.browserSidebarProfilePill)
            .foregroundStyle(Color.theme.textMuted)
            .lineLimit(1)
        }
      }
      Spacer(minLength: Theme.Space.tick)
      if let badgeCount {
        Text("\(badgeCount)")
          .font(Font.theme.browserConsoleBadge)
          .foregroundStyle(Color.theme.onAccent)
          .padding(.horizontal, 5)
          .frame(minWidth: 16, minHeight: 16)
          .background(Capsule().fill(Color.theme.accentPrimary))
      }
      if let shortcut {
        EditorKeyCap(content: .text(shortcut))
      }
    }
    .padding(.horizontal, 9)
    .padding(.vertical, subtitle == nil ? 6 : 7)
    .background(
      RoundedRectangle(cornerRadius: Theme.Radius.row)
        .fill(backgroundColor)
    )
    .opacity(isEnabled ? 1 : Theme.Opacity.browserButtonDisabled)
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .onTapGesture {
      guard isEnabled else { return }
      action()
    }
  }

  private var iconColor: Color {
    if isDanger && isHovered && isEnabled { return Color.theme.danger }
    return isHovered && isEnabled ? Color.theme.textPrimary : Color.theme.textMuted
  }

  private var titleColor: Color {
    if isDanger && isHovered && isEnabled { return Color.theme.danger }
    return isHovered && isEnabled ? Color.theme.textPrimary : Color.theme.textSecondary
  }

  private var backgroundColor: Color {
    guard isHovered && isEnabled else { return .clear }
    return isDanger ? Color.theme.danger.opacity(0.14) : Color.theme.selectionFill
  }
}
