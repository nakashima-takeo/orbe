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
  var onToggleAlwaysExternal: () -> Void = {}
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
    let hasURL = activeURL != nil
    let hasLivePage = session.hasLiveWebPage
    let hasUnderlyingHandoffPage = session.activeHandoffState?.hasUnderlyingPage ?? false
    let activeTab = session.activeStandardTab
    let activeProfileId = session.activeProfileId
    let activeProfile = activeProfileId.flatMap { store.profile(id: $0) }
    let activeHost = session.activeSiteHostKey
    let isAlwaysExternal =
      session.activeHandoffDomain.map { store.isExternalHandoffHost($0) } ?? false
    let zoomPercent = session.activeZoomPercent
    let activeDownloadsCount = session.downloadManager.activeDownloads(for: activeProfileId).count

    VStack(alignment: .leading, spacing: 0) {
      siteIdentityHeader(host: activeHost, profile: activeProfile)
      zoomRow(zoomPercent: zoomPercent, isEnabled: hasLivePage)
      dividerLine

      pageActionRows(
        hasURL: hasURL,
        hasLivePage: hasLivePage,
        hasUnderlyingHandoffPage: hasUnderlyingHandoffPage,
        activeTab: activeTab)
      dividerLine

      sectionLabel(localization.string(.browserMoreSiteSection))
      siteSettingRows(hasURL: hasURL, isAlwaysExternal: isAlwaysExternal)
      dividerLine

      utilityRows(activeDownloadsCount: activeDownloadsCount)
    }
    .padding(Theme.Space.note)
  }

  private func siteIdentityHeader(host: String?, profile: BrowserProfile?) -> some View {
    HStack(spacing: Theme.Layout.browserSidebarHeaderGap) {
      if let profile {
        Circle()
          .fill(profile.color.themeColor)
          .frame(width: Theme.Layout.browserSidebarDot, height: Theme.Layout.browserSidebarDot)
      }
      if let host {
        fontResolver.text(host, base: Theme.Typography.browserSidebarProfilePill)
          .font(Font.theme.browserSidebarProfilePill)
          .foregroundStyle(Color.theme.textPrimary)
          .lineLimit(1)
          .truncationMode(.head)
          .environment(\.layoutDirection, .leftToRight)
      } else {
        fontResolver.text(
          localization.string(.browserNewTabTitle), base: Theme.Typography.browserSidebarProfilePill
        )
        .font(Font.theme.browserSidebarProfilePill)
        .foregroundStyle(Color.theme.textPrimary)
        .lineLimit(1)
        .truncationMode(.tail)
      }
      Spacer(minLength: Theme.Space.tick)
      if let profile {
        fontResolver.text(profile.name, base: Theme.Typography.browserSidebarMeta)
          .font(Font.theme.browserSidebarMeta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.tail)
          .browserMaxWidth(Theme.Layout.browserSidebarProfilePillMaxWidth)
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
          dimsWhenDisabled: isEnabled,
          tooltip: localization.string(.browserMoreZoomOutTooltip),
          action: actions.onZoomOut
        ) {
          BrowserGlyphView(
            glyph: BrowserGlyphs.minus, size: 11, color: Color.theme.textSecondary)
        }
        BrowserZoomSegmentButton(
          minWidth: 44,
          isEnabled: isEnabled,
          dimsWhenDisabled: false,
          tooltip: localization.string(.browserMoreZoomResetTooltip),
          action: actions.onZoomReset
        ) {
          Text("\(zoomPercent)%")
            .font(Font.theme.browserZoomValue)
            .foregroundStyle(Color.theme.textPrimary)
        }
        BrowserZoomSegmentButton(
          isEnabled: isEnabled && zoomPercent < BrowserZoom.maxPercent,
          dimsWhenDisabled: isEnabled,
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
    }
    .padding(.horizontal, 9)
    .padding(.top, 4)
    .padding(.bottom, 7)
    .opacity(isEnabled ? 1 : Theme.Opacity.browserButtonDisabled)
  }

  @ViewBuilder
  private func pageActionRows(
    hasURL: Bool, hasLivePage: Bool, hasUnderlyingHandoffPage: Bool, activeTab: BrowserTab?
  ) -> some View {
    BrowserMoreActionRow(
      glyph: BrowserGlyphs.copy,
      title: localization.string(.browserMoreCopyURL),
      shortcut: "⌘⇧C",
      isEnabled: hasURL,
      action: actions.onCopyURL)

    BrowserMoreActionRow(
      glyph: BrowserGlyphs.find,
      title: localization.string(.browserMoreFindInPage),
      shortcut: "⌘F",
      isEnabled: hasLivePage,
      action: actions.onFindInPage)

    let pinState = Self.resolvePinState(
      activeTab: activeTab, hasURL: hasURL, hasUnderlyingHandoffPage: hasUnderlyingHandoffPage)
    BrowserMoreActionRow(
      glyph: BrowserGlyphs.pin,
      title: localization.string(pinState.titleKey),
      isEnabled: pinState.isEnabled,
      action: actions.onTogglePin)

    BrowserMoreActionRow(
      glyph: BrowserGlyphs.print,
      title: localization.string(.browserMorePrint),
      shortcut: "⌘P",
      isEnabled: hasLivePage,
      action: actions.onPrint)
  }

  @ViewBuilder
  private func siteSettingRows(hasURL: Bool, isAlwaysExternal: Bool) -> some View {
    let browserName = session.services.defaultExternalBrowserName()

    BrowserMoreActionRow(
      glyph: BrowserGlyphs.trash,
      title: localization.string(.browserMoreClearSiteData),
      subtitle: localization.string(.browserMoreClearSiteDataNote),
      isDanger: true,
      isEnabled: hasURL,
      action: actions.onClearSiteData)

    let alwaysExternalSubtitle: String =
      if isAlwaysExternal {
        if let browserName {
          localization.format(.browserMoreAlwaysExternalOnNamed, browserName)
        } else {
          localization.string(.browserMoreAlwaysExternalOnGeneric)
        }
      } else {
        localization.string(.browserMoreAlwaysExternalOff)
      }
    BrowserMoreToggleRow(
      glyph: BrowserGlyphs.externalTransfer,
      title: localization.string(.browserMoreAlwaysExternal),
      subtitle: alwaysExternalSubtitle,
      isOn: isAlwaysExternal,
      isEnabled: hasURL,
      action: actions.onToggleAlwaysExternal)

    let externalTitle: String =
      if let browserName {
        localization.format(.browserMoreOpenInNamedBrowser, browserName)
      } else {
        localization.string(.browserMoreOpenInExternalBrowser)
      }
    BrowserMoreActionRow(
      glyph: BrowserGlyphs.external,
      title: externalTitle,
      shortcut: "⌘⇧O",
      isEnabled: hasURL,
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

  static func resolvePinState(
    activeTab: BrowserTab?, hasURL: Bool, hasUnderlyingHandoffPage: Bool
  ) -> (titleKey: L10nKey, isEnabled: Bool) {
    guard let activeTab else {
      return (.browserMorePin, false)
    }
    let canToggle = !hasUnderlyingHandoffPage
    switch activeTab.section {
    case .favorite:
      return (.browserMoreAlreadyFavorite, false)
    case .pinned:
      return (.browserMoreUnpin, canToggle)
    case .today:
      return (.browserMorePin, hasURL && canToggle)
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
