import SwiftUI

/// Console / Network ドロワー内のログ行とヘッダ補助ボタン。
struct BrowserConsoleLogRow: View {
  let entry: BrowserConsoleEntry

  var body: some View {
    HStack(alignment: .top, spacing: 7) {
      leadingIndicator
        .frame(width: 12, height: 14, alignment: .center)
        .padding(.top, 1)
      VStack(alignment: .leading, spacing: 2) {
        Text(entry.message)
          .font(Font.theme.browserConsoleLog)
          .foregroundStyle(textColor)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
        if !entry.source.isEmpty {
          Text(entry.source)
            .font(Font.theme.browserSidebarMeta)
            .foregroundStyle(Color.theme.textMuted)
            .lineLimit(1)
            .truncationMode(.middle)
        }
      }
    }
    .padding(.horizontal, 7)
    .padding(.vertical, 5)
    .background(
      RoundedRectangle(cornerRadius: 6)
        .fill(backgroundColor)
    )
  }

  @ViewBuilder
  private var leadingIndicator: some View {
    switch entry.level {
    case .error, .evalError:
      BrowserGlyphView(glyph: BrowserGlyphs.errorCross, size: 10, color: Color.theme.danger)
    case .warn:
      BrowserGlyphView(
        glyph: BrowserGlyphs.warnTriangle, size: 11, color: Color.theme.browserConsoleWarn)
    case .evalInput:
      BrowserGlyphView(glyph: BrowserGlyphs.evalPrompt, size: 10, color: Color.theme.accentBright)
    case .evalResult:
      BrowserGlyphView(glyph: BrowserGlyphs.evalReturn, size: 10, color: Color.theme.textMuted)
    case .log, .info, .debug:
      Circle()
        .fill(Color.theme.textMuted.opacity(0.45))
        .frame(width: 4, height: 4)
    }
  }

  private var textColor: Color {
    switch entry.level {
    case .error, .evalError: Color.theme.danger
    case .warn: Color.theme.browserConsoleWarn
    case .evalInput: Color.theme.textPrimary
    case .evalResult: Color.theme.accentBright
    case .log, .info, .debug: Color.theme.textSecondary
    }
  }

  private var backgroundColor: Color {
    switch entry.level {
    case .error, .evalError: Color.theme.browserConsoleRowErrorBg
    case .warn: Color.theme.browserConsoleRowWarnBg
    default: .clear
    }
  }
}

struct BrowserNetworkLogRow: View {
  let entry: BrowserNetworkEntry
  let localization: LocalizationStore

  var body: some View {
    HStack(spacing: 7) {
      Text(statusBadgeText)
        .font(Font.theme.browserSidebarMeta)
        .foregroundStyle(statusColor)
        .lineLimit(1)
        .fixedSize()
        .frame(minWidth: 34, alignment: .leading)
      Text(entry.method)
        .font(Font.theme.browserSidebarMeta)
        .foregroundStyle(Color.theme.textMuted)
        .fixedSize()
      Text(entry.url)
        .font(Font.theme.browserConsoleLog)
        .foregroundStyle(entry.isFailureError ? Color.theme.danger : Color.theme.textSecondary)
        .lineLimit(1)
        .truncationMode(.middle)
      Spacer(minLength: Theme.Space.tick)
      Text("\(entry.durationMs)ms")
        .font(Font.theme.browserSidebarMeta)
        .foregroundStyle(Color.theme.textMuted)
        .monospacedDigit()
        .fixedSize()
    }
    .padding(.horizontal, 7)
    .padding(.vertical, 5)
    .background(
      RoundedRectangle(cornerRadius: 6)
        .fill(rowBackground)
    )
  }

  private var statusBadgeText: String {
    if entry.aborted { return localization.string(.browserNetworkAborted) }
    if entry.isOpaque { return "OPAQUE" }
    if entry.status == 0 { return "ERR" }
    return "\(entry.status)"
  }

  private var statusColor: Color {
    if entry.aborted || entry.isOpaque { return Color.theme.textMuted }
    if entry.isFailureError { return Color.theme.danger }
    if entry.isClientError { return Color.theme.browserConsoleWarn }
    return Color.theme.success
  }

  private var rowBackground: Color {
    if entry.isFailureError { return Color.theme.browserConsoleRowErrorBg }
    if entry.isClientError { return Color.theme.browserConsoleRowWarnBg }
    return .clear
  }
}

struct BrowserConsoleInspectorButton: View {
  let title: String
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    HStack(spacing: 4) {
      Text(title)
        .font(Font.theme.browserConsoleTab)
        .foregroundStyle(isHovered ? Color.theme.textPrimary : Color.theme.textSecondary)
        .lineLimit(1)
        .truncationMode(.tail)
      BrowserGlyphView(
        glyph: BrowserGlyphs.externalArrow, size: 10,
        color: isHovered ? Color.theme.textPrimary : Color.theme.textMuted)
    }
    .padding(.horizontal, 7)
    .frame(height: 22)
    .background(
      RoundedRectangle(cornerRadius: 5)
        .fill(isHovered ? Color.theme.surfaceInk.opacity(0.08) : .clear)
    )
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .onTapGesture(perform: action)
    .help(title)
  }
}

struct BrowserConsoleIconButton: View {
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
      RoundedRectangle(cornerRadius: 5)
        .fill(isHovered ? Color.theme.surfaceInk.opacity(0.08) : .clear)
    )
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .onTapGesture(perform: action)
    .help(tooltip)
  }
}
