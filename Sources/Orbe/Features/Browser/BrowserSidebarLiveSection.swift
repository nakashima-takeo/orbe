import AppKit
import SwiftUI

/// `BrowserSidebarRoot` の最上部スロット（自由スペース＝Favorites / ローカルスペース＝LIVE 自動検知）。
extension BrowserSidebarRoot {
  @ViewBuilder
  func topSlot(space: BrowserSpace, activeTabId: UUID?, activeLiveId: UUID?) -> some View {
    switch space.kind {
    case .free:
      let favorites = store.tabs(in: space.id, section: .favorite)
      if !favorites.isEmpty {
        let columns = Array(
          repeating: GridItem(.flexible(), spacing: Theme.Space.note), count: 4)
        LazyVGrid(columns: columns, spacing: Theme.Space.note) {
          ForEach(favorites) { tab in
            BrowserFavoriteTile(
              tab: tab, isActive: tab.id == activeTabId,
              hasUnderlyingHandoffPage: handoffStateStore.states[tab.id]?.hasUnderlyingPage == true,
              localization: localization,
              onSelect: { actions.onSelectTab(tab.id) },
              onMenuAction: { actions.onTabMenuAction($0, tab.id) })
          }
        }
        .padding(.top, 2)
        .padding(.horizontal, 10)
        .padding(.bottom, Theme.Space.step)
      }
    case .local:
      if let workspaceId = space.workspaceId {
        BrowserSidebarLiveSection(
          entries: liveStore.entries(for: workspaceId),
          activeLiveId: activeLiveId,
          localization: localization,
          onSelect: actions.onSelectLive,
          onRemoveStopped: actions.onRemoveStoppedLive,
          onMenuAction: actions.onLiveMenuAction)
      }
    }
  }
}

/// ローカルスペース最上部の `LIVE` セクション。エントリ 0 件時は縦領域を消費しない。
struct BrowserSidebarLiveSection: View {
  let entries: [BrowserLiveEntry]
  let activeLiveId: UUID?
  let localization: LocalizationStore
  let onSelect: (UUID) -> Void
  let onRemoveStopped: (UUID) -> Void
  let onMenuAction: (BrowserContextMenu.LiveAction, UUID) -> Void

  var body: some View {
    if entries.isEmpty {
      EmptyView()
    } else {
      let runningCount = entries.reduce(into: 0) { count, entry in
        if entry.isRunning { count += 1 }
      }
      VStack(spacing: 0) {
        headerRow(runningCount: runningCount)
        VStack(spacing: Theme.Space.note) {
          ForEach(entries) { entry in
            BrowserSidebarLiveCard(
              entry: entry,
              isActive: entry.id == activeLiveId,
              localization: localization,
              onSelect: { onSelect(entry.id) },
              onRemove: { onRemoveStopped(entry.id) },
              onMenuAction: { onMenuAction($0, entry.id) })
          }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, Theme.Space.step)
      }
    }
  }

  private func headerRow(runningCount: Int) -> some View {
    HStack(spacing: Theme.Space.note) {
      HStack(spacing: 5) {
        BrowserLiveDotView(
          isRunning: runningCount > 0, size: Theme.Layout.browserLiveHeaderDot)
        Text(localization.string(.browserSidebarSectionLive))
          .font(Font.theme.browserSidebarMeta)
          .tracking(0.6)
          .foregroundStyle(
            runningCount > 0 ? Color.theme.browserLiveBadgeText : Color.theme.textMuted)
      }
      .fixedSize()
      Rectangle()
        .fill(Color.theme.browserBarBorder)
        .frame(height: Theme.Stroke.hairline)
      Text(localization.format(.browserSidebarLiveAutoCount, runningCount))
        .font(Font.theme.browserSidebarMeta)
        .foregroundStyle(Color.theme.textMuted)
        .fixedSize()
    }
    .padding(.horizontal, Theme.Space.beat)
    .frame(height: 20)
    .padding(.bottom, 5)
  }
}

/// 稼働中／停止中の状態ドット（稼働＝緑塗り円＋発光影、停止＝中抜きリングで色と形の双方で識別可能）。
struct BrowserLiveDotView: View {
  let isRunning: Bool
  let size: CGFloat

  var body: some View {
    if isRunning {
      Circle()
        .fill(Color.theme.browserLiveDot)
        .frame(width: size, height: size)
        .shadow(color: Color.theme.browserLiveDot.opacity(0.55), radius: size * 0.65, x: 0, y: 0)
    } else {
      Circle()
        .strokeBorder(Color.theme.textMuted, lineWidth: 1.25)
        .frame(width: size, height: size)
    }
  }
}

/// 下端ローカルスペースボタン右端の稼働件数ピル。長い workspace 名でも欠落させないため `.fixedSize()` 保護する。
struct BrowserLiveCountPill: View {
  let count: Int

  var body: some View {
    HStack(spacing: 3) {
      Circle()
        .fill(Color.theme.browserLiveDot)
        .frame(
          width: Theme.Layout.browserLiveSwitcherDot,
          height: Theme.Layout.browserLiveSwitcherDot)
      Text("\(count)")
        .font(Font.theme.browserLiveCount)
        .foregroundStyle(Color.theme.browserLiveBadgeText)
        .lineLimit(1)
    }
    .padding(.horizontal, 4)
    .padding(.vertical, 1)
    .background(Capsule().fill(Color.theme.browserLivePillBg))
    .fixedSize()
  }
}

/// 1 列コンパクト `LIVE` カード（高さ 44pt・角丸 9pt）。
private struct BrowserSidebarLiveCard: View {
  let entry: BrowserLiveEntry
  let isActive: Bool
  let localization: LocalizationStore
  let onSelect: () -> Void
  let onRemove: () -> Void
  let onMenuAction: (BrowserContextMenu.LiveAction) -> Void
  @State private var isHovered = false
  @State private var isRemoveHovered = false
  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    ZStack {
      Color.clear
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)

      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: Theme.Space.note) {
          HStack(spacing: Theme.Space.note) {
            BrowserLiveDotView(isRunning: entry.isRunning, size: Theme.Layout.browserLiveDot)
            fontResolver.text(entry.hostPortLabel, base: Theme.Typography.browserLiveHost)
              .font(Font.theme.browserLiveHost)
              .foregroundStyle(Color.theme.textPrimary)
              .lineLimit(1)
              .truncationMode(.tail)
              .environment(\.layoutDirection, .leftToRight)
            Spacer(minLength: Theme.Space.tick)
          }
          .contentShape(Rectangle())
          .onTapGesture(perform: onSelect)

          if !entry.isRunning {
            stoppedTrailingControl
          }
        }
        .frame(height: Theme.Layout.browserSidebarCloseButton)

        fontResolver.text(entry.worktreeLabel, base: Theme.Typography.browserSidebarMeta)
          .font(Font.theme.browserSidebarMeta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
          .onTapGesture(perform: onSelect)
      }
      .padding(.horizontal, 9)
    }
    .frame(maxWidth: .infinity)
    .frame(height: Theme.Layout.browserLiveCardHeight)
    .background(
      RoundedRectangle(cornerRadius: Theme.Layout.browserLiveCardRadius).fill(fillColor)
    )
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Layout.browserLiveCardRadius)
        .strokeBorder(borderColor, lineWidth: isActive ? 1.5 : Theme.Stroke.hairline)
    )
    .opacity(entry.isRunning ? 1 : Theme.Opacity.browserLiveStopped)
    .onHover { hovered in
      isHovered = hovered
      if !hovered { isRemoveHovered = false }
    }
    .contextMenu {
      ForEach(BrowserContextMenu.liveItems(isRunning: entry.isRunning)) { item in
        switch item {
        case .action(let action, let key):
          Button(localization.string(key)) { onMenuAction(action) }
        case .separator:
          Divider()
        }
      }
    }
    .help("\(entry.hostPortLabel) · \(entry.worktreeLabel)")
  }

  @ViewBuilder
  private var stoppedTrailingControl: some View {
    if isHovered {
      BrowserGlyphView(
        glyph: BrowserGlyphs.close, size: 10,
        color: isRemoveHovered ? Color.theme.textPrimary : Color.theme.textMuted
      )
      .frame(
        width: Theme.Layout.browserSidebarCloseButton,
        height: Theme.Layout.browserSidebarCloseButton
      )
      .background(
        RoundedRectangle(cornerRadius: Theme.Layout.browserSidebarChipRadius)
          .fill(isRemoveHovered ? Color.theme.surfaceInk.opacity(0.12) : .clear)
      )
      .contentShape(Rectangle())
      .onHover { isRemoveHovered = $0 }
      .onTapGesture(perform: onRemove)
      .help(localization.string(.browserSidebarLiveRemoveTooltip))
    } else {
      Text(localization.string(.browserSidebarLiveStopped))
        .font(Font.theme.browserSidebarMeta)
        .foregroundStyle(Color.theme.textMuted)
        .lineLimit(1)
        .fixedSize()
    }
  }

  private var fillColor: Color {
    if isActive { return Color.theme.selectionFill }
    if isHovered { return Color.theme.surfaceInk.opacity(Theme.Opacity.browserSidebarFavHover) }
    return Color.theme.surfaceInk.opacity(Theme.Opacity.browserSidebarFavFill)
  }

  private var borderColor: Color {
    isActive
      ? Color.theme.accentPrimary.opacity(Theme.Opacity.browserSidebarFavActiveBorder)
      : Color.theme.surfaceInk.opacity(Theme.Opacity.browserSidebarFavBorder)
  }
}

/// `BrowserLayerView` からの `LIVE` サイドバー操作ハンドラ。
extension BrowserLayerView {
  func selectLiveFromSidebar(_ entryId: UUID) {
    closePopover()
    endURLEditingKeepingFocus()
    _ = session.selectLiveEntry(entryId)
    closeSidebarOverlay(focusingBrowser: false)
    focusBrowser()
  }

  func removeStoppedLiveFromSidebar(_ entryId: UUID) {
    closePopover()
    endURLEditingKeepingFocus()
    _ = session.removeStoppedLiveEntry(entryId)
    focusBrowser()
  }

  func handleLiveMenuAction(_ action: BrowserContextMenu.LiveAction, entryId: UUID) {
    switch action {
    case .open:
      selectLiveFromSidebar(entryId)
    case .copyURL:
      closePopover()
      endURLEditingKeepingFocus()
      if session.copyLiveURL(entryId) != nil {
        showToast(localization.string(.browserToastCopiedURL))
      }
      focusBrowser()
    case .openExternal:
      closePopover()
      endURLEditingKeepingFocus()
      if session.openLiveEntryExternally(entryId) != nil {
        showOpenedExternalToast()
      }
      focusBrowser()
    case .closeRunning:
      closePopover()
      endURLEditingKeepingFocus()
      _ = session.closeRunningLiveEntry(entryId)
      focusBrowser()
    case .removeStopped:
      removeStoppedLiveFromSidebar(entryId)
    }
  }
}
