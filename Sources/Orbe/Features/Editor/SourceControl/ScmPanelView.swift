import AppKit
import SwiftUI

/// 左の列: ソース管理パネル。上から、タブの行（「変更 N」「グラフ」と、右端に再読込と「…」）、変更のタブなら絞り込みの欄と
/// 変更の列（区分の見出し・ファイルの行・注記の行。AppKit）、グラフのタブならグラフの列（AppKit。左の列の残りの高さを全部取る）。
/// git 管理外の根では「表示できません」の一言だけ（見出しと理由は本体が出す）。部分ごとに別の view にして、読む値が変わった
/// 部分だけを組み直す。
/// 根が変わると面は panel と列を組で作り直すので、中身は panel で同一視する（そうしないと載せた列の AppKit と言語の追従が
/// 前の根のまま残る）。
struct ScmPanelView: View {
  let panel: ScmPanel
  let list: RowList<ScmListSource>
  let graphList: RowList<ScmGraphSource>
  /// フォーカスを本体の行き先へ移す（空の絞り込みの欄の esc）。
  let focusBody: () -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    EditorSidebarPanel {
      if panel.isManaged == false {
        EditorSidebarNote(text: l10n.string(.editorUnavailable))
      } else {
        ScmTabs(panel: panel)
        switch panel.tab {
        case .changes:
          ScmFilterRow(panel: panel, focusBody: focusBody)
          ScmList(panel: panel, list: list)
            .padding(.horizontal, Theme.Layout.editorScmListInset)
            .padding(.bottom, Theme.Layout.editorScmListBottom)
        case .graph:
          ScmGraphList(panel: panel, list: graphList)
            .padding(.top, Theme.Layout.editorScmGraphTop)
        }
      }
    }
    .id(ObjectIdentifier(panel))
    .onDisappear(perform: panel.panelDidHide)
  }
}

/// タブの行: 「変更 N」（N は変更のあるファイルの数）「グラフ」と、右端に再読込（status とグラフと HEAD の push 済みを
/// 読み直す）・…（プル / プッシュ / フェッチ）。
private struct ScmTabs: View {
  let panel: ScmPanel
  @Environment(\.localization) private var l10n

  var body: some View {
    EditorSidebarTabs(
      items: [
        .init(tab: .changes, title: l10n.string(.editorScmChanges), count: panel.count),
        .init(tab: .graph, title: l10n.string(.editorScmGraph), count: nil),
      ], selected: panel.tab, select: panel.show
    ) {
      HStack(spacing: Theme.Layout.editorScmToolGap) {
        ScmToolButton(
          glyph: EditorGlyphs.refresh, help: l10n.string(.editorScmRefresh), isEnabled: true,
          action: panel.refresh)
        ScmToolButton(
          glyph: EditorGlyphs.more, help: l10n.string(.editorScmMoreActions), isEnabled: true,
          menu: moreMenu)
      }
    }
  }

  /// …（項目は開いた時点の姿で照らす）。
  private func moreMenu() -> NSMenu {
    let canNetwork = panel.commitState.canNetwork
    return ScmMenu.make([
      ScmMenu.Item(l10n.string(.editorScmPull), canNetwork, panel.pull),
      ScmMenu.Item(l10n.string(.editorScmPush), canNetwork, panel.control.push),
      ScmMenu.Item(l10n.string(.editorScmFetch), canNetwork, panel.control.fetch),
    ])
  }
}

/// 絞り込みの欄（余白 左右 8・下 8、高さ 26。PR のパネルの絞り込みの欄と同じ枠）。枠のどこを押しても焦点が入る・esc は字が
/// 在れば消し、空なら本体へ・変換中の字は確定まで入らない・↵ と ⇥ は何もしない。焦点の出入りはパネルへ写す。
private struct ScmFilterRow: View {
  let panel: ScmPanel
  let focusBody: () -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    EditorFieldFrame(height: Theme.Layout.editorPrFilterField, isFocused: panel.isFilterFocused) {
      EditorTextField(
        text: panel.filter, placeholder: l10n.string(.editorFilterPlaceholder),
        font: Theme.Typography.editorTreeFilter, placeholderColor: Theme.Color.editorMuted,
        onTextChange: panel.setFilter,
        onFocusChange: { panel.isFilterFocused = $0 },
        onEscape: { _ in
          if panel.filter.isEmpty {
            focusBody()
          } else {
            panel.setFilter("")
          }
        })
    }
    .padding(.horizontal, Theme.Layout.editorSidebarTabsPadX)
    .padding(.bottom, Theme.Layout.editorSidebarTabsPadX)
  }
}

/// ツール 20（radius 4・hover 地 fill .08 で字が上がる。既定の字 muted）。押せない姿は字を薄くし、押しても何もしない。
/// `menu` を渡すと押下で OS のメニューを出す。
struct ScmToolButton: View {
  let glyph: EditorGlyphs.Glyph
  let help: String
  let isEnabled: Bool
  var action: () -> Void = {}
  var menu: (() -> NSMenu)?
  @State private var hovering = false
  @Environment(\.colorScheme) private var scheme

  private static let hoverAlpha = 0.08
  private static let disabledOpacity = 0.35

  var body: some View {
    let lit = hovering && isEnabled
    EditorGlyphView(
      glyph: glyph, size: Theme.Layout.editorScmGlyph,
      color: lit ? Color.theme.editorText : Color.theme.editorMuted
    )
    .opacity(isEnabled ? 1 : Self.disabledOpacity)
    .frame(width: Theme.Layout.editorScmTool, height: Theme.Layout.editorScmTool)
    .background(
      RoundedRectangle(cornerRadius: Theme.Radius.sm)
        .fill(lit ? EditorInk(scheme).fill(Self.hoverAlpha) : .clear)
    )
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .overlay {
      if let menu { ScmMenuAnchor(help: help, isEnabled: isEnabled, menu: menu) }
    }
    .onTapGesture { if isEnabled, menu == nil { action() } }
    .help(help)
  }
}

/// 変更の列（pane が持つ `RowList`）を載せる。読む値（行の版・選択・送る要求の版・焦点の要求・絵文字の字体）をここで読んで
/// 列へ渡し、言語が変われば行の文言を読み直させる。
private struct ScmList: View {
  let panel: ScmPanel
  let list: RowList<ScmListSource>
  @Environment(\.chromeFontResolver) private var fontResolver
  @Environment(\.localization) private var l10n

  var body: some View {
    RowListHost(
      list: list, rowsVersion: panel.rowsVersion, selection: panel.selection,
      revealVersion: panel.revealVersion, emoji: fontResolver.emojiFont,
      wantsFocus: panel.wantsListFocus
    )
    .onChange(of: l10n.language, initial: true) { _, language in
      guard list.list.source.language != language else { return }
      list.list.source.language = language
      list.list.reloadRows()
    }
  }
}

/// グラフの列（pane が持つ `RowList`）を載せる。焦点を持たない列なので、選択も焦点の要求も渡さない。
private struct ScmGraphList: View {
  let panel: ScmPanel
  let list: RowList<ScmGraphSource>
  @Environment(\.chromeFontResolver) private var fontResolver
  @Environment(\.localization) private var l10n

  var body: some View {
    RowListHost(
      list: list, rowsVersion: panel.graphRowsVersion, selection: nil,
      emoji: fontResolver.emojiFont, wantsFocus: false
    )
    .onChange(of: l10n.language, initial: true) { _, language in
      guard list.list.source.language != language else { return }
      list.list.source.language = language
      list.list.reloadRows()
    }
  }
}
