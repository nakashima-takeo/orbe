import SwiftUI

/// ダウンロード一覧ポップオーバーから `BrowserLayerView` への一方向コールバック束。
final class BrowserDownloadsActions {
  var onCancel: (UUID) -> Void = { _ in }
  var onRevealInFinder: (URL) -> Void = { _ in }
  var onClearCompleted: () -> Void = {}
  var onOpenFolder: () -> Void = {}
}

/// ダウンロード一覧ポップオーバー（`⌘J` / `⋯` → ダウンロード）。
struct BrowserDownloadsPopover: View {
  let manager: BrowserDownloadManager
  let profileId: UUID?
  let localization: LocalizationStore
  let actions: BrowserDownloadsActions

  var body: some View {
    let scopedItems = manager.items(for: profileId)
    VStack(alignment: .leading, spacing: 0) {
      header
      Rectangle()
        .fill(Color.theme.browserBarBorder)
        .frame(height: Theme.Stroke.hairline)
        .padding(.horizontal, Theme.Space.note)
        .padding(.vertical, Theme.Space.tick)

      if scopedItems.isEmpty {
        Text(localization.string(.browserDownloadsEmpty))
          .font(Font.theme.browserSidebarAction)
          .foregroundStyle(Color.theme.textMuted)
          .frame(maxWidth: .infinity, alignment: .center)
          .padding(.vertical, 22)
          .padding(.horizontal, Theme.Space.beat)
      } else {
        VStack(spacing: 3) {
          ForEach(scopedItems) { item in
            BrowserDownloadItemRow(
              item: item,
              localization: localization,
              onCancel: { actions.onCancel(item.id) },
              onReveal: { url in actions.onRevealInFinder(url) })
          }
        }
      }
    }
    .padding(Theme.Space.note)
  }

  private var header: some View {
    HStack(spacing: Theme.Space.note) {
      Text(localization.string(.browserDownloadsTitle))
        .font(Font.theme.browserPopoverTitle)
        .foregroundStyle(Color.theme.textPrimary)
      Spacer(minLength: 0)
      if manager.hasFinishedItems(for: profileId) {
        BrowserDownloadsHeaderButton(
          title: localization.string(.browserDownloadsClearCompleted),
          action: actions.onClearCompleted)
      }
      BrowserDownloadsIconButton(
        glyph: BrowserGlyphs.folder,
        tooltip: localization.string(.browserDownloadsOpenFolder),
        action: actions.onOpenFolder)
    }
    .padding(.horizontal, Theme.Space.step)
    .padding(.vertical, 5)
  }
}

/// サイドバー下端（スペース切替バー直上）へ進行中ダウンロードがある間だけ表示するコンパクト進捗カード。
struct BrowserSidebarDownloadCard: View {
  let activeItems: [BrowserDownloadItem]
  let localization: LocalizationStore
  let onTap: () -> Void
  @State private var isHovered = false

  var body: some View {
    if let primary = activeItems.first {
      let extraCount = activeItems.count - 1
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: Theme.Space.note) {
          BrowserGlyphView(
            glyph: BrowserGlyphs.download, size: 12, color: Color.theme.accentBright)
          Text(primary.filename)
            .font(Font.theme.browserConsoleTab)
            .foregroundStyle(Color.theme.textPrimary)
            .lineLimit(1)
            .truncationMode(.middle)
          Spacer(minLength: Theme.Space.tick)
          if extraCount > 0 {
            Text(localization.format(.browserDownloadsCardMore, extraCount))
              .font(Font.theme.browserSidebarMeta)
              .foregroundStyle(Color.theme.textMuted)
              .fixedSize()
          }
        }

        GeometryReader { proxy in
          let ratio = primary.progress ?? 0.35
          ZStack(alignment: .leading) {
            Capsule()
              .fill(Color.theme.surfaceInk.opacity(0.09))
            Capsule()
              .fill(Color.theme.accentPrimary)
              .frame(width: max(6, proxy.size.width * ratio))
          }
        }
        .frame(height: 3)

        HStack(spacing: Theme.Space.tick) {
          Text(BrowserDownloadFormat.progressSummary(for: primary, localization: localization))
            .font(Font.theme.browserSidebarMeta)
            .foregroundStyle(Color.theme.textMuted)
            .lineLimit(1)
          Spacer(minLength: 0)
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
      .background(
        RoundedRectangle(cornerRadius: Theme.Radius.row)
          .fill(
            isHovered
              ? Color.theme.surfaceInk.opacity(0.08) : Color.theme.browserSunken)
      )
      .overlay(
        RoundedRectangle(cornerRadius: Theme.Radius.row)
          .strokeBorder(Color.theme.browserBarBorder, lineWidth: Theme.Stroke.hairline)
      )
      .padding(.horizontal, Theme.Space.step)
      .padding(.bottom, Theme.Space.step)
      .contentShape(Rectangle())
      .onHover { isHovered = $0 }
      .onTapGesture(perform: onTap)
    }
  }
}

private struct BrowserDownloadItemRow: View {
  let item: BrowserDownloadItem
  let localization: LocalizationStore
  let onCancel: () -> Void
  let onReveal: (URL) -> Void
  @State private var isHovered = false

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      BrowserGlyphView(
        glyph: BrowserGlyphs.download,
        size: 13,
        color: iconColor)
      VStack(alignment: .leading, spacing: 3) {
        Text(item.filename)
          .font(Font.theme.browserSidebarAction)
          .foregroundStyle(Color.theme.textPrimary)
          .lineLimit(1)
          .truncationMode(.middle)
        if item.state.isInProgress {
          GeometryReader { proxy in
            let ratio = item.progress ?? 0.35
            ZStack(alignment: .leading) {
              Capsule().fill(Color.theme.surfaceInk.opacity(0.09))
              Capsule()
                .fill(Color.theme.accentPrimary)
                .frame(width: max(6, proxy.size.width * ratio))
            }
          }
          .frame(height: 3)
        }
        Text(BrowserDownloadFormat.rowMeta(for: item, localization: localization))
          .font(Font.theme.browserSidebarMeta)
          .foregroundStyle(metaColor)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      Spacer(minLength: Theme.Space.tick)
      actionButton
    }
    .padding(.horizontal, 9)
    .padding(.vertical, 7)
    .background(
      RoundedRectangle(cornerRadius: Theme.Radius.row)
        .fill(isHovered ? Color.theme.surfaceInk.opacity(0.06) : .clear)
    )
    .onHover { isHovered = $0 }
  }

  @ViewBuilder
  private var actionButton: some View {
    switch item.state {
    case .inProgress:
      BrowserDownloadsIconButton(
        glyph: BrowserGlyphs.close,
        tooltip: localization.string(.browserDownloadsCancelTooltip),
        action: onCancel)
    case .completed:
      if let url = item.destinationURL {
        BrowserDownloadsIconButton(
          glyph: BrowserGlyphs.folder,
          tooltip: localization.string(.browserDownloadsRevealTooltip),
          action: { onReveal(url) })
      }
    case .cancelled, .failed:
      EmptyView()
    }
  }

  private var iconColor: Color {
    switch item.state {
    case .inProgress: Color.theme.accentBright
    case .completed: Color.theme.success
    case .cancelled: Color.theme.textMuted
    case .failed: Color.theme.danger
    }
  }

  private var metaColor: Color {
    if case .failed = item.state { return Color.theme.danger }
    return Color.theme.textMuted
  }
}

private struct BrowserDownloadsHeaderButton: View {
  let title: String
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    Text(title)
      .font(Font.theme.browserSidebarMeta)
      .foregroundStyle(isHovered ? Color.theme.textPrimary : Color.theme.textMuted)
      .padding(.horizontal, 6)
      .padding(.vertical, 3)
      .background(
        RoundedRectangle(cornerRadius: Theme.Radius.sm)
          .fill(isHovered ? Color.theme.surfaceInk.opacity(0.08) : .clear)
      )
      .contentShape(Rectangle())
      .onHover { isHovered = $0 }
      .onTapGesture(perform: action)
  }
}

private struct BrowserDownloadsIconButton: View {
  let glyph: BrowserGlyphs.Glyph
  let tooltip: String
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    BrowserGlyphView(
      glyph: glyph, size: 12,
      color: isHovered ? Color.theme.textPrimary : Color.theme.textMuted
    )
    .frame(width: 22, height: 22)
    .background(
      RoundedRectangle(cornerRadius: Theme.Radius.sm)
        .fill(isHovered ? Color.theme.surfaceInk.opacity(0.10) : .clear)
    )
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .onTapGesture(perform: action)
    .help(tooltip)
  }
}

enum BrowserDownloadFormat {
  static func byteString(_ bytes: Int64, localization: LocalizationStore) -> String {
    max(0, bytes).formatted(
      .byteCount(style: .file, allowedUnits: .all, spellsOutZero: false)
        .locale(localization.language.dateLocale))
  }

  static func progressSummary(
    for item: BrowserDownloadItem, localization: LocalizationStore
  ) -> String {
    if let progress = item.progress {
      let pct = Int((progress * 100).rounded())
      let received = byteString(item.receivedBytes, localization: localization)
      let expected = byteString(item.expectedBytes, localization: localization)
      return "\(pct)% · \(received) / \(expected)"
    }
    if item.receivedBytes > 0 {
      return byteString(item.receivedBytes, localization: localization)
    }
    return localization.string(.commonLoading)
  }

  static func rowMeta(for item: BrowserDownloadItem, localization: LocalizationStore) -> String {
    switch item.state {
    case .inProgress:
      return progressSummary(for: item, localization: localization)
    case .completed:
      let label = localization.string(.browserDownloadsStateCompleted)
      let size = max(item.receivedBytes, item.expectedBytes)
      return size > 0 ? "\(label) · \(byteString(size, localization: localization))" : label
    case .cancelled:
      return localization.string(.browserDownloadsStateCancelled)
    case .failed(let reason):
      let label = localization.string(.browserDownloadsStateFailed)
      return reason.isEmpty ? label : "\(label) · \(reason)"
    }
  }
}
