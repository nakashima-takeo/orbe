import SwiftUI

/// タブ追加メニューを置く位置: 連内「＋」（選んでいるタブの連＝同じ worktree のタブの並びの右端の「＋」）の矩形と、タブ行の横スクロールの見える範囲。
/// タブ行の中に重ねると行の高さで切られるので、2 つの矩形を preference でウィンドウのルート（`AppShell`）まで渡し、そこで重ねる。
struct TabAddMenuAnchor: PreferenceKey {
  var plus: Anchor<CGRect>?
  var viewport: Anchor<CGRect>?

  static let defaultValue = TabAddMenuAnchor()

  static func reduce(value: inout TabAddMenuAnchor, nextValue: () -> TabAddMenuAnchor) {
    let next = nextValue()
    value.plus = next.plus ?? value.plus
    value.viewport = next.viewport ?? value.viewport
  }
}

private struct TabAddMenuOpenKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  /// タブ追加メニューが開いているか。`AppShell` が前面のオーバーレイから導出して注入し、連内「＋」の強調が読む。
  var tabAddMenuOpen: Bool {
    get { self[TabAddMenuOpenKey.self] }
    set { self[TabAddMenuOpenKey.self] = newValue }
  }
}

/// 開いているタブ追加メニューをウィンドウに重ねる層。左端を連内「＋」の左端に合わせ、タブ行の下端から少し下げて置き、
/// ウィンドウの端を越えるなら内側へずらす。「＋」がタブ行の見える範囲から外れたら閉じる。メニューの外のクリックは閉じるだけで、
/// クリックもスクロールも、メニューの下にあるタブ行や端末へは届かない。フォーカスを持ち、↑↓（端で反対側へ回る）・↵・esc を受ける。
struct TabAddMenuLayer: View {
  let model: TabAddMenuModel
  /// 見出しに出す連の名前。
  let heading: String
  let anchors: TabAddMenuAnchor
  @FocusState private var focused: Bool

  var body: some View {
    GeometryReader { proxy in
      let plus = anchors.plus.map { proxy[$0] }
      let visible = Self.isVisible(plus, in: anchors.viewport.map { proxy[$0] })
      ZStack(alignment: .topLeading) {
        Color.clear
          .contentShape(Rectangle())
          .onTapGesture { model.onDismiss() }
        if visible, let plus {
          FloatingMenuPlacement(
            origin: CGPoint(x: plus.minX, y: plus.maxY + Chrome.tabRowPadY + Theme.Space.tick)
          ) {
            TabAddMenuCard(model: model, heading: heading)
          }
        }
      }
      .onChange(of: visible) { was, now in
        if was, !now { model.onDismiss() }
      }
    }
    .focusable()
    .focusEffectDisabled()
    .focused($focused)
    .onKeyPress { press in
      switch press.key {
      case .upArrow:
        model.move(-1)
        return .handled
      case .downArrow:
        model.move(1)
        return .handled
      case .return:
        model.activate()
        return .handled
      case .escape:
        model.onDismiss()
        return .handled
      default:
        return .ignored
      }
    }
    .onChange(of: model.focusToken, initial: true) { focused = true }
  }

  /// 「＋」の矩形が見える範囲と重なっているか。どちらかが無ければ見えていない。
  private static func isVisible(_ plus: CGRect?, in viewport: CGRect?) -> Bool {
    guard let plus, let viewport else { return false }
    return plus.intersects(viewport)
  }
}

/// タブ追加メニューの寸法。
private enum TabAddMenuMetrics {
  static let width: CGFloat = 196
  static let headingHeight: CGFloat = 20
  static let rowHeight: CGFloat = 24
  static let rowRadius: CGFloat = 6
  static let rowSpacing: CGFloat = 7
  static let leadSize: CGFloat = 11
  static let defaultDot: CGFloat = 4.5
}

/// タブ追加メニューの中身: 見出し「〈連の名前〉 に追加」、agent の行、区切り、shell の行、区切り、会話を再開の行、フッター。
struct TabAddMenuCard: View {
  let model: TabAddMenuModel
  let heading: String
  @Environment(\.localization) private var l10n

  var body: some View {
    let rows = model.rows
    GlassPanel(level: .popup) {
      VStack(alignment: .leading, spacing: 0) {
        Text(l10n.format(.tabAddMenuHeading, heading))
          .font(Font(Theme.Typography.sectionLabel.monospacedWeight(.medium)))
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.tail)
          .padding(.horizontal, Theme.Space.step)
          .frame(height: TabAddMenuMetrics.headingHeight)
        ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
          if row == .shell || row == .resumeSession, i > 0 {
            Rectangle()
              .fill(Color.theme.surface1)
              .frame(height: Theme.Stroke.hairline)
              .padding(.vertical, 3)
              .padding(.horizontal, Theme.Space.tick)
          }
          rowView(row, at: i)
        }
        footer
      }
      // パネルの縁は内側に描かれるので、縁の内側から 4 空ける。
      .padding(Theme.Space.tick + Theme.Stroke.hairline)
      .frame(width: TabAddMenuMetrics.width, alignment: .leading)
    }
  }

  private func rowView(_ row: TabAddMenuModel.Row, at index: Int) -> some View {
    let enabled = model.isEnabled(row)
    let selected = model.selected == index
    let isDefault: Bool
    let label: String
    switch row {
    case .agent(let agent):
      isDefault = model.isDefault(agent)
      label = agent.displayName(l10n: l10n)
    case .shell:
      isDefault = false
      label = "shell"
    case .resumeSession:
      isDefault = false
      label = l10n.string(.tabAddMenuResumeSession)
    }
    return HStack(spacing: TabAddMenuMetrics.rowSpacing) {
      lead(row, isDefault: isDefault, selected: selected)
      Text(verbatim: label)
        .font(Font.theme.chrome)
        .foregroundStyle(
          selected || isDefault ? Color.theme.textPrimary : Color.theme.textSecondary
        )
        .lineLimit(1)
      if isDefault { PaletteTag(text: l10n.string(.tabAddMenuDefaultTag)) }
      Spacer(minLength: 0)
      trail(row, isDefault: isDefault, selected: selected)
    }
    .padding(.horizontal, Theme.Space.step)
    .frame(height: TabAddMenuMetrics.rowHeight)
    .background(
      RoundedRectangle(cornerRadius: TabAddMenuMetrics.rowRadius)
        .fill(selected ? Color.theme.selectionFill : Color.clear)
    )
    .opacity(enabled ? 1 : Theme.Opacity.disabled)
    // 無効行もタップを受けて背景幕の閉じる判定へ流さない（抑止は model.activate が担う）。
    .contentShape(Rectangle())
    .onTapGesture { model.activate(at: index) }
    .onHover { if $0 { model.select(at: index) } }
  }

  /// 行の頭: 既定の agent は点、shell は端末の線画、会話を再開は履歴の線画、ほかは空き。
  @ViewBuilder
  private func lead(_ row: TabAddMenuModel.Row, isDefault: Bool, selected: Bool) -> some View {
    ZStack {
      switch row {
      case .shell:
        MarkGlyph(
          kind: .terminal, width: TabAddMenuMetrics.leadSize,
          color: selected ? Color.theme.textSecondary : Color.theme.textMuted)
      case .resumeSession:
        MarkGlyph(
          kind: .history, width: TabAddMenuMetrics.leadSize,
          color: selected ? Color.theme.textSecondary : Color.theme.textMuted)
      case .agent:
        if isDefault {
          Circle()
            .fill(Color.theme.accentBright)
            .frame(width: TabAddMenuMetrics.defaultDot, height: TabAddMenuMetrics.defaultDot)
        }
      }
    }
    .frame(width: TabAddMenuMetrics.leadSize, height: TabAddMenuMetrics.leadSize)
  }

  /// 行の末尾に出すもの: 既定の agent・shell・会話を再開の行は対応するキー、既定でない agent の行は選んでいる間だけ「既定に」のボタン。
  @ViewBuilder
  private func trail(_ row: TabAddMenuModel.Row, isDefault: Bool, selected: Bool) -> some View {
    switch row {
    case .agent(let agent):
      if isDefault {
        keyHint(.launchDefaultAgent)
      } else if selected {
        TabAddMenuSetDefaultButton(title: l10n.string(.tabAddMenuSetDefault)) {
          model.onSetDefault(agent)
        }
      }
    case .shell:
      keyHint(.newTab)
    case .resumeSession:
      keyHint(.showClosedAgentsPalette)
    }
  }

  private func keyHint(_ action: ChromeAction) -> some View {
    Text(verbatim: HelpCatalog.key(for: action))
      .font(Font.theme.meta)
      .tracking(0.4)
      .foregroundStyle(Color.theme.textMuted)
      .lineLimit(1)
      .fixedSize()
  }

  private var footer: some View {
    VStack(spacing: 0) {
      Rectangle()
        .fill(Color.theme.surface1)
        .frame(height: Theme.Stroke.hairline)
      HStack(spacing: 10) {
        Text(verbatim: "↵ " + l10n.string(.tabAddMenuHintOpen))
        Text(verbatim: "esc " + l10n.string(.tabAddMenuHintClose))
      }
      .font(Font.theme.meta)
      .foregroundStyle(Color.theme.textMuted)
      .lineLimit(1)
      .padding(.top, 5)
      .padding(.horizontal, Theme.Space.step)
      .padding(.bottom, Theme.Space.hair)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.top, 3)
  }
}

/// 行の末尾の「既定に」。ホバー中は背景と文字を強調する。押しても行は開かない。
private struct TabAddMenuSetDefaultButton: View {
  let title: String
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Text(verbatim: title)
      .font(Font.theme.sectionLabel)
      .foregroundStyle(hovering ? Color.theme.textPrimary : Color.theme.textMuted)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, Theme.Space.tick)
      .padding(.vertical, 1)
      .background(
        RoundedRectangle(cornerRadius: Theme.Radius.sm)
          .fill(hovering ? Color.theme.surfaceInk.opacity(0.08) : Color.clear)
      )
      .contentShape(Rectangle())
      .onTapGesture(perform: action)
      .onHover { hovering = $0 }
  }
}
