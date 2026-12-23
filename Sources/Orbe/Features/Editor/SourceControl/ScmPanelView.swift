import AppKit
import SwiftUI

/// 左の列: ソース管理パネル。上から、タブの行（「変更 N」「グラフ」と、右端に再読込と「…」）、変更のタブなら絞り込みの欄・
/// 変更の列（AppKit）・未 push のコミット（1 件以上のとき）、グラフのタブなら共有のコミット一覧（`CommitListHost`）。
/// git 管理外の根では「表示できません」の一言だけ（見出しと理由は本体が出す）。部分ごとに別の view にして、読む値が変わった
/// 部分だけを組み直す。
/// 根が変わると面は panel と列を組で作り直すので、中身は panel で同一視する（そうしないと載せた列の AppKit と言語の追従が
/// 前の根のまま残る）。
struct ScmPanelView: View {
  let panel: ScmPanel
  let list: RowList<ScmListSource>
  let graphList: RowList<CommitListSource>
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
          ScmUnpushedCommitsFooter(panel: panel)
        case .graph:
          CommitListHost(list: graphList, model: panel.commitTree)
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
        .init(
          tab: .changes, title: l10n.string(.editorScmChanges),
          count: panel.count > 0 ? panel.count : nil),
        .init(tab: .graph, title: l10n.string(.editorScmGraph), count: nil),
      ], selected: panel.tab, select: panel.onSelectTab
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
    return ActionMenu.make([
      [
        ActionMenu.Item(l10n.string(.editorScmPull), canNetwork, panel.pull),
        ActionMenu.Item(l10n.string(.editorScmPush), canNetwork, panel.control.push),
        ActionMenu.Item(l10n.string(.editorScmFetch), canNetwork, panel.control.fetch),
      ]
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
      wantsFocus: panel.wantsChangesListFocus
    )
    .onChange(of: l10n.language, initial: true) { _, language in
      guard list.list.source.language != language else { return }
      list.list.source.language = language
      list.list.reloadRows()
    }
  }
}

/// 変更タブ下部の「未 push のコミット」枠。0 件では非表示、5 件以上では 4 行分の高さ（88pt）で内部スクロールする。
private struct ScmUnpushedCommitsFooter: View {
  let panel: ScmPanel
  @Environment(\.colorScheme) private var scheme
  @Environment(\.localization) private var l10n

  private static let hairlineAlpha = 0.07

  var body: some View {
    let commits = panel.unpushedCommits
    if !commits.isEmpty {
      let countText =
        panel.unpushedCountHasMore ? "\(commits.count)+" : "\(commits.count)"
      VStack(alignment: .leading, spacing: 0) {
        Rectangle()
          .fill(EditorInk(scheme).hairline(Self.hairlineAlpha))
          .frame(height: Theme.Stroke.hairline)
        VStack(alignment: .leading, spacing: 0) {
          Text(l10n.format(.editorScmUnpushedCommits, countText))
            .font(Font.theme.editorScmUnpushedHeading)
            .tracking(Theme.Typography.editorScmUnpushedHeadingTracking)
            .foregroundStyle(Color.theme.editorMuted)
            .lineLimit(1)
            .padding(.bottom, Theme.Layout.editorScmUnpushedHeadingBottom)
          let visibleRows = min(commits.count, Theme.Layout.editorScmUnpushedMaxVisibleRows)
          let listHeight = CGFloat(visibleRows) * Theme.Layout.editorScmUnpushedRow
          ScrollView(.vertical) {
            rows(commits)
              .onGeometryChange(for: CGFloat.self) {
                $0.frame(in: .named(EditorSideRoot.space)).minY
              } action: {
                panel.unpushedRows.contentTop = $0
              }
          }
          .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(EditorSideRoot.space))
          } action: {
            panel.unpushedRows.viewport = $0
          }
          .scrollBounceBehavior(.basedOnSize)
          .scrollIndicators(
            commits.count > Theme.Layout.editorScmUnpushedMaxVisibleRows ? .automatic : .never
          )
          .frame(maxHeight: listHeight)
        }
        .padding(.top, Theme.Layout.editorScmUnpushedPadTop)
        .padding(.horizontal, Theme.Layout.editorScmUnpushedPadX)
        .padding(.bottom, Theme.Layout.editorScmUnpushedPadBottom)
      }
    }
  }

  private func rows(_ commits: [GitUnpushedCommit]) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(commits, id: \.oid) { commit in
        ScmUnpushedCommitRow(
          commit: commit, isMenuTarget: commit.oid == panel.unpushedMenuTarget
        ) {
          panel.onSelectUnpushedCommit(commit.oid)
        }
      }
    }
  }
}

private struct ScmUnpushedCommitRow: View {
  let commit: GitUnpushedCommit
  /// 右クリックのメニューの対象か（枠を付ける）。
  let isMenuTarget: Bool
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    HStack(spacing: Theme.Layout.editorScmUnpushedRowGap) {
      Circle()
        .fill(Color.theme.accentBright)
        .frame(width: Theme.Layout.editorScmUnpushedDot, height: Theme.Layout.editorScmUnpushedDot)
      Text(commit.subject)
        .font(Font.theme.editorScmUnpushedTitle)
        .foregroundStyle(hovering ? Color.theme.textPrimary : Color.theme.textSecondary)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: Theme.Layout.editorScmUnpushedRowGap)
      Text(String(commit.oid.prefix(7)))
        .font(Font.theme.editorScmUnpushedSha)
        .foregroundStyle(Color.theme.editorMuted)
        .lineLimit(1)
        .fixedSize()
    }
    .padding(.horizontal, Theme.Layout.editorScmUnpushedRowPadX)
    .frame(height: Theme.Layout.editorScmUnpushedRow)
    .background(
      RoundedRectangle(cornerRadius: Theme.Layout.editorScmUnpushedRowRadius)
        .fill(
          hovering
            ? Color.theme.surfaceInk.opacity(Theme.Opacity.editorScmUnpushedRowHover) : .clear)
    )
    .overlay {
      if isMenuTarget {
        RoundedRectangle(cornerRadius: Theme.Layout.editorScmUnpushedRowRadius)
          .strokeBorder(
            Color.theme.accentPrimary, lineWidth: Theme.Layout.editorMenuTargetStroke
          )
          .allowsHitTesting(false)
      }
    }
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .onTapGesture(perform: action)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
  }
}
