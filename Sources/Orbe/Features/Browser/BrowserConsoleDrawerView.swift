import AppKit
import Observation
import SwiftUI

/// Console / Network ドロワーのタブ種別。
enum BrowserConsoleTab: Equatable, Sendable {
  case console
  case network
}

/// Console / Network ドロワーの表示状態モデル（ウィンドウ単一・`BrowserLayerView` 所有）。
@Observable @MainActor
final class BrowserConsoleDrawerModel {
  var isOpen = false
  var activeTab: BrowserConsoleTab = .console
  var filter: BrowserConsoleFilter = .all
  var placement: BrowserConsolePlacement = .right
  var evalText = ""
  var evalFocusToken = 0
  var isEvalFocused = false
  var canEvaluate = false
  /// 現在アクティブタブの Console ログ（タブ切替ごとに差し替える）。
  var activeLog: BrowserConsoleLog?
}

/// Console / Network ドロワーから `BrowserLayerView` への一方向コールバック束。
final class BrowserConsoleDrawerActions {
  var canFocusEval: () -> Bool = { true }
  var onSelectTab: (BrowserConsoleTab) -> Void = { _ in }
  var onClear: () -> Void = {}
  var onOpenSafariInspector: () -> Void = {}
  var onClose: () -> Void = {}
  var onEvaluate: (String) -> Bool = { _ in false }
  var onCancelEval: () -> Void = {}
}

/// 軽量 Console / Network ドロワー（広幅は右側 368pt、狭幅は下部配置）。
struct BrowserConsoleDrawerView: View {
  @Bindable var model: BrowserConsoleDrawerModel
  let store: BrowserStore
  let localization: LocalizationStore
  let actions: BrowserConsoleDrawerActions

  var body: some View {
    HStack(spacing: 0) {
      if model.placement == .right {
        Rectangle()
          .fill(Color.theme.browserBarBorder)
          .frame(width: Theme.Stroke.hairline)
      }
      VStack(spacing: 0) {
        if model.placement == .bottom {
          Rectangle()
            .fill(Color.theme.browserBarBorder)
            .frame(height: Theme.Stroke.hairline)
        }
        headerBar
        if model.activeTab == .console {
          filterBar
        }
        logBody
        if model.activeTab == .console {
          evalRow
        }
        footerBar
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.theme.browserSidebarBg)
    }
    .environment(\.localization, localization)
  }

  private var headerBar: some View {
    VStack(spacing: 0) {
      HStack(spacing: Theme.Space.tick) {
        tabButton(.console, title: localization.string(.browserConsoleTabConsole))
        tabButton(.network, title: localization.string(.browserConsoleTabNetwork))
        Spacer(minLength: 0)
        BrowserConsoleIconButton(
          glyph: BrowserGlyphs.clearLogs,
          tooltip: localization.string(.browserConsoleClearTooltip),
          action: actions.onClear)
        inspectorButton
        BrowserConsoleIconButton(
          glyph: BrowserGlyphs.close,
          tooltip: localization.string(.browserConsoleCloseTooltip),
          action: actions.onClose)
      }
      .padding(.horizontal, 10)
      .frame(height: Theme.Layout.browserConsoleHeaderHeight - Theme.Stroke.hairline)

      Rectangle()
        .fill(Color.theme.browserBarBorder)
        .frame(height: Theme.Stroke.hairline)
    }
  }

  private var filterBar: some View {
    VStack(spacing: 0) {
      HStack(spacing: Theme.Space.tick) {
        filterChip(.all, title: localization.string(.browserConsoleFilterAll))
        filterChip(.errors, title: localization.string(.browserConsoleFilterErrors))
        filterChip(.warnings, title: localization.string(.browserConsoleFilterWarnings))
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 10)
      .frame(height: 26)

      Rectangle()
        .fill(Color.theme.browserBarBorder)
        .frame(height: Theme.Stroke.hairline)
    }
  }

  @ViewBuilder
  private var logBody: some View {
    switch model.activeTab {
    case .console:
      let rows = model.activeLog?.filteredEntries(filter: model.filter) ?? []
      if rows.isEmpty {
        emptyPlaceholder(localization.string(.browserConsoleEmpty))
      } else {
        ScrollView(.vertical) {
          LazyVStack(alignment: .leading, spacing: 3) {
            ForEach(rows) { entry in
              BrowserConsoleLogRow(entry: entry)
            }
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 8)
        }
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    case .network:
      let rows = model.activeLog?.networkEntries ?? []
      if rows.isEmpty {
        emptyPlaceholder(localization.string(.browserNetworkEmpty))
      } else {
        ScrollView(.vertical) {
          LazyVStack(alignment: .leading, spacing: 3) {
            ForEach(rows) { entry in
              BrowserNetworkLogRow(entry: entry, localization: localization)
            }
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 8)
        }
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }

  private var evalRow: some View {
    VStack(spacing: 0) {
      Rectangle()
        .fill(Color.theme.browserBarBorder)
        .frame(height: Theme.Stroke.hairline)

      HStack(spacing: 7) {
        BrowserGlyphView(
          glyph: BrowserGlyphs.evalPrompt, size: 11,
          color: model.canEvaluate ? Color.theme.accentBright : Color.theme.textMuted)
        if model.canEvaluate {
          BrowserInlineTextField(
            text: $model.evalText,
            placeholder: localization.string(.browserConsoleEvalPlaceholder),
            font: Theme.Typography.browserConsoleLog,
            focusToken: model.evalFocusToken,
            selectAllOnFocus: false,
            clearOnCommit: true,
            canFocus: actions.canFocusEval,
            onFocusChange: { model.isEvalFocused = $0 },
            onCommit: actions.onEvaluate,
            onCancel: actions.onCancelEval
          )
          .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        } else {
          Text(localization.string(.browserConsoleEvalPlaceholder))
            .font(Font.theme.browserConsoleLog)
            .foregroundStyle(Color.theme.textMuted)
            .opacity(Theme.Opacity.browserButtonDisabled)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
      }
      .padding(.horizontal, 10)
      .frame(height: Theme.Layout.browserConsoleEvalHeight - Theme.Stroke.hairline)
    }
  }

  private var isMCPAllowed: Bool {
    let profileId =
      store.activeTab.flatMap { store.profileId(forTab: $0.id) }
      ?? store.activeSpace?.profileId
    return profileId.flatMap { store.profile(id: $0)?.mcpAllowed } ?? false
  }

  private var footerBar: some View {
    let mcpAllowed = isMCPAllowed
    return VStack(spacing: 0) {
      Rectangle()
        .fill(Color.theme.browserBarBorder)
        .frame(height: Theme.Stroke.hairline)

      HStack(spacing: Theme.Space.note) {
        BrowserGlyphView(
          glyph: mcpAllowed ? BrowserGlyphs.shield : BrowserGlyphs.lock,
          size: 11,
          color: mcpAllowed ? Color.theme.success : Color.theme.textMuted)
        Text(
          localization.string(
            mcpAllowed ? .browserConsoleMCPAllowed : .browserConsoleMCPBlocked)
        )
        .font(Font.theme.browserSidebarProfilePill)
        .foregroundStyle(Color.theme.textMuted)
        .lineLimit(1)
        .truncationMode(.tail)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 10)
      .frame(height: Theme.Layout.browserConsoleFooterHeight - Theme.Stroke.hairline)
      .background(Color.theme.browserSunken)
    }
  }

  private func tabButton(_ tab: BrowserConsoleTab, title: String) -> some View {
    let selected = model.activeTab == tab
    return Text(title)
      .font(Font.theme.browserConsoleTab)
      .foregroundStyle(selected ? Color.theme.textPrimary : Color.theme.textMuted)
      .lineLimit(1)
      .padding(.horizontal, 9)
      .frame(height: 24)
      .background(
        RoundedRectangle(cornerRadius: 6)
          .fill(
            selected
              ? Color.theme.surfaceInk.opacity(Theme.Opacity.browserButtonActive) : .clear)
      )
      .layoutPriority(1)
      .contentShape(Rectangle())
      .onTapGesture {
        actions.onSelectTab(tab)
      }
  }

  private func filterChip(_ filter: BrowserConsoleFilter, title: String) -> some View {
    let selected = model.filter == filter
    return Text(title)
      .font(Font.theme.browserSidebarMeta)
      .foregroundStyle(selected ? Color.theme.textPrimary : Color.theme.textMuted)
      .padding(.horizontal, 7)
      .frame(height: 18)
      .background(
        RoundedRectangle(cornerRadius: Theme.Radius.sm)
          .fill(selected ? Color.theme.selectionFill : .clear)
      )
      .contentShape(Rectangle())
      .onTapGesture { model.filter = filter }
  }

  private var inspectorButton: some View {
    BrowserConsoleInspectorButton(
      title: localization.string(.browserConsoleInspector),
      action: actions.onOpenSafariInspector)
  }

  private func emptyPlaceholder(_ message: String) -> some View {
    Text(message)
      .font(Font.theme.browserConsoleLog)
      .foregroundStyle(Color.theme.textMuted)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
      .padding(Theme.Space.bar)
  }
}

/// Console / Network ドロワーの host。host 自身は first responder を奪わず、子孫の入力欄のみフォーカスを受ける。
final class BrowserConsoleDrawerHost: NSHostingView<BrowserConsoleDrawerView> {
  override var acceptsFirstResponder: Bool { false }
}
