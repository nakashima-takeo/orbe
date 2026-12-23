import SwiftUI

/// ツリー行 20: 左から余白 4・深さぶんの字下げ・シェブロンの枠（ファイルの行は空き）・アイコン・名前を並べ、同じ階層の
/// フォルダとファイルでアイコンと名前の左端がそろう。フォルダの名前は、連なり（1 つしか子の無いフォルダを `/` でつないだ
/// 1 行）の前の段を弱い色、最後の段を太く強い色で出し、幅が足りなければ頭から省く。右端に git の状態の字。選択の行は選択の
/// 地、開いている行は淡い地と枠、ほかはホバーで淡い地（どれも行の高さいっぱいの角丸 6）。右クリックのメニューの対象の行は、
/// 同じ角丸の accent の枠（連なりの行は、対象の段だけ → `TreeChainName`）。選択の行と祖先の行は字下げの線が accent。
/// ファイル行は押すと仮の文書として開き、2 回目の押下（ダブルクリック）で普通の文書として開く——1 回目をダブル
/// クリックの判定で待たせない。開いている行の印の枠は、行の押下の外に重ねる——× の押下を、行のダブルクリックの 1 回目に
/// 数えさせない。
struct TreeRowView: View {
  let row: FileTree.Row
  let tree: FileTree
  let shell: EditorShellModel
  @State private var hovering = false
  @Environment(\.colorScheme) private var scheme
  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    let ink = EditorInk(scheme)
    HStack(spacing: 0) {
      TreeGuides(depth: row.depth, accent: row.isOnSelectionPath, ink: ink)
      switch row.kind {
      case .directory(let isExpanded):
        TreeTwistie(open: isExpanded)
        FolderIconView(name: row.name, isOpen: isExpanded)
          .padding(.trailing, Theme.Layout.editorTreeIconGap)
        if row.chain.isEmpty {
          fontResolver.text(row.name, base: Theme.Typography.editorTreeFolder)
            .font(Font.theme.editorTreeFolder)
            .foregroundStyle(Color.theme.textPrimary)
            .lineLimit(1)
            .truncationMode(.head)
        } else {
          TreeChainName(row: row, menuTarget: tree.menuTarget, shell: shell)
        }
      case .file:
        TreeTwistie(open: nil)
        FileIconView(name: row.name)
          .padding(.trailing, Theme.Layout.editorTreeIconGap)
        fontResolver.text(row.name, base: Theme.Typography.editorTreeRow)
          .font(Font.theme.editorTreeRow)
          .foregroundStyle(
            row.isSelected || row.mark != nil ? Color.theme.textPrimary : Color.theme.textSecondary
          )
          .lineLimit(1)
          .truncationMode(.tail)
      case .input: EmptyView()
      }
      Spacer(minLength: 0)
      if row.mark != nil {
        // 印の枠の場所（枠は行の押下の外に重ねる → 下の overlay）。
        Color.clear
          .frame(width: Theme.Layout.editorItemListMark)
          .padding(.trailing, Self.markGap)
      }
      if let badge = row.badge {
        Text(badge.label)
          .font(Font.theme.editorTreeBadge)
          .foregroundStyle(badge.color)
          .frame(width: Theme.Layout.editorTreeBadge)
      }
    }
    .padding(.leading, Theme.Layout.editorTreeRowLeading)
    .padding(.trailing, Theme.Layout.editorTreeRowTrailing)
    .frame(height: Theme.Layout.editorRow)
    .background(ground(ink))
    .overlay {
      if row.chain.isEmpty, tree.menuTarget == row.id {
        RoundedRectangle(cornerRadius: Theme.Layout.editorTreeRowRadius)
          .strokeBorder(
            Color.theme.accentPrimary, lineWidth: Theme.Layout.editorMenuTargetStroke
          )
          .allowsHitTesting(false)
      }
    }
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .onTapGesture {
      switch row.kind {
      case .directory: tree.toggle(row.id)
      case .file(let url, _, _): shell.open(url, .preview)
      case .input: break
      }
    }
    .simultaneousGesture(
      TapGesture(count: 2).onEnded {
        if case .file(let url, _, _) = row.kind { shell.open(url, .pinned) }
      }
    )
    .overlay(alignment: .trailing) {
      if case .file(let url, _, let mark?) = row.kind {
        TreeMarkButton(mark: mark) { frame in shell.closeDocument(url, frame) }
          .padding(.trailing, markTrailing)
      }
    }
  }

  /// 印の枠の右の空き。枠の中央の丸の右端から、状態の字の列までが `editorTreeDotGap` になる。
  static let markGap =
    Theme.Layout.editorTreeDotGap
    - (Theme.Layout.editorItemListMark - Theme.Layout.editorItemDot) / 2

  /// 重ねた印の枠の右の空き（行の右の余白・枠の右の空き・git の字の列）。
  private var markTrailing: CGFloat {
    Theme.Layout.editorTreeRowTrailing + Self.markGap
      + (row.badge == nil ? 0 : Theme.Layout.editorTreeBadge)
  }

  /// 地: 選択の行は選択の地、開いている行は淡い地と枠、ほかはホバーで淡い地（どれも行の高さいっぱいの角丸 6）。
  private func ground(_ ink: EditorInk) -> some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Layout.editorTreeRowRadius)
    let isOpen = row.mark != nil && !row.isSelected
    let fill: Color =
      row.isSelected
      ? Color.theme.editorListSelection
      : isOpen
        ? Color.theme.surfaceInk.opacity(Theme.Opacity.editorTreeOpen)
        : hovering ? ink.fill(Theme.Opacity.editorTreeHover) : .clear
    return shape.fill(fill)
      .overlay {
        if isOpen {
          shape.strokeBorder(
            Color.theme.surfaceInk.opacity(Theme.Opacity.editorTreeOpenBorder),
            lineWidth: Theme.Stroke.hairline)
        }
      }
  }
}

/// 連なりの行の名前（前の段は弱い色、最後の段は太く強い色）。字の実際の配置から、右クリックの当たりに使う段の範囲を知らせ、
/// メニューの対象の段の名前だけに、accent の枠と淡い地を付けて字を強い色にする。
private struct TreeChainName: View {
  let row: FileTree.Row
  let menuTarget: String?
  let shell: EditorShellModel
  @Environment(\.chromeFontResolver) private var fontResolver

  /// 段の名前の字に付ける印（連なりの中の番号）。
  private struct SegmentMark: TextAttribute {
    let index: Int
  }

  /// 段の名前の、行の名前の中での横の範囲。
  private struct Name {
    let index: Int
    var minX: CGFloat
    var maxX: CGFloat
  }

  var body: some View {
    text
      .lineLimit(1)
      .truncationMode(.head)
      .backgroundPreferenceValue(Text.LayoutKey.self) { layouts in
        GeometryReader { proxy in
          let names = Self.names(in: layouts, proxy)
          let left = proxy.frame(in: .named(EditorSideRoot.space)).minX
          let segments = Self.segments(names, from: left, width: proxy.size.width)
          ZStack(alignment: .topLeading) {
            if let target = row.chain.firstIndex(where: { $0 == menuTarget }),
              let name = names.first(where: { $0.index == target })
            {
              mark.frame(width: name.maxX - name.minX).offset(x: name.minX)
            }
          }
          .onChange(of: segments, initial: true) { _, segments in
            shell.updateExplorerLayout { $0.segments[row.id] = segments }
          }
        }
      }
  }

  private var text: Text {
    let last = row.chain.count - 1
    return row.chain.enumerated().reduce(Text(verbatim: "")) { text, segment in
      let isLast = segment.offset == last
      let isStrong = isLast || segment.element == menuTarget
      let name = fontResolver.text(
        FileTree.name(of: segment.element),
        base: isLast ? Theme.Typography.editorTreeFolder : Theme.Typography.editorTreeRow
      )
      .font(isLast ? Font.theme.editorTreeFolder : Font.theme.editorTreeRow)
      .foregroundStyle(isStrong ? Color.theme.textPrimary : Color.theme.textSecondary)
      .customAttribute(SegmentMark(index: segment.offset))
      guard !isLast else { return text + name }
      return text + name
        + Text(verbatim: "/")
        .font(Font.theme.editorTreeRow)
        .foregroundStyle(Color.theme.textSecondary)
    }
  }

  /// 段の名前の枠（名前の外側に沿う）と地。
  private var mark: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Layout.editorMenuTargetSegmentRadius)
    let stroke = Theme.Layout.editorMenuTargetStroke
    return shape.fill(
      Color.theme.accentPrimary.opacity(Theme.Opacity.editorMenuTargetSegment)
    )
    .overlay {
      shape.inset(by: -stroke / 2).stroke(Color.theme.accentPrimary, lineWidth: stroke)
    }
  }

  /// 見えている段の名前（左から）。頭が省かれていれば、最初の字は「…」で、隠れた段の印が付いているので除く。
  private static func names(in layouts: Text.LayoutKey.Value, _ proxy: GeometryProxy) -> [Name] {
    guard let anchored = layouts.first, let line = anchored.layout.first else { return [] }
    let origin = proxy[anchored.origin].x
    var names: [Name] = []
    for run in line.dropFirst(anchored.layout.isTruncated ? 1 : 0) {
      guard let index = run[SegmentMark.self]?.index else { continue }
      let bounds = run.typographicBounds.rect.offsetBy(dx: origin, dy: 0)
      if names.last?.index == index {
        names[names.count - 1].maxX = bounds.maxX
      } else {
        names.append(Name(index: index, minX: bounds.minX, maxX: bounds.maxX))
      }
    }
    return names
  }

  /// 段の当たり——前の段は次の段の名前の手前まで。最初の段は行の名前の左端から、最後の段は右端まで。
  private static func segments(_ names: [Name], from left: CGFloat, width: CGFloat)
    -> [ExplorerLayout.Segment]
  {
    names.indices.map { index in
      let start = index == 0 ? 0 : names[index].minX
      let end = index == names.count - 1 ? width : names[index + 1].minX
      return ExplorerLayout.Segment(
        index: names[index].index, span: left + start..<left + max(start, end))
    }
  }
}

/// 開いている行の印の枠 16。× か丸で、丸は枠にポインタがある間だけ × に替わる。× はホバーで枠に地が付く。押すと、枠（左の
/// 列の host の座標）を添えて文書を閉じる（行の押下にはならない。続く押下の扱いは受け手が決める）。
struct TreeMarkButton: View {
  let mark: EditorItemListRow.Mark
  let action: (CGRect) -> Void
  @State private var hovering = false
  @State private var frame = CGRect.zero
  @Environment(\.colorScheme) private var scheme
  @Environment(\.localization) private var l10n

  var body: some View {
    let size = Theme.Layout.editorItemListMark
    let shape = RoundedRectangle(cornerRadius: Theme.Radius.sm)
    ZStack {
      if mark == .close || hovering {
        shape.fill(
          hovering ? EditorInk(scheme).fill(Theme.Opacity.editorItemListMarkHover) : .clear)
        EditorGlyphView(
          glyph: EditorGlyphs.close, size: Theme.Layout.editorItemListMarkGlyph,
          color: hovering ? Color.theme.textPrimary : Color.theme.editorMuted)
      } else {
        EditorMarkDot(mark, size: Theme.Layout.editorItemDot)
      }
    }
    .frame(width: size, height: size)
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .onGeometryChange(for: CGRect.self) {
      $0.frame(in: .named(EditorSideRoot.space))
    } action: {
      frame = $0
    }
    .onTapGesture { action(frame) }
    .help(l10n.string(.editorItemListClose))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(l10n.string(.editorItemListClose))
    .accessibilityAddTraits(.isButton)
  }
}

/// 新規作成の行内入力。現れたら焦点を取り（窓か面が持っているとき）、Enter で作る、Esc で取り消す。
/// 名前はツリーの状態に束ねる——容器が行を捨てて作り直しても打ちかけは残り、入力の終わりは view の寿命では
/// なく状態が落ちること。焦点はエクスプローラーが絞り込みの欄と 1 つの値で持ち、その出入りはエクスプローラーが扱う。
struct InlineInputRow: View {
  let row: FileTree.Row
  let isDirectory: Bool
  let generation: Int
  let tree: FileTree
  let shell: EditorShellModel
  var focus: FocusState<FileTree.ExplorerFocus?>.Binding
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    HStack(spacing: 0) {
      TreeGuides(depth: row.depth, accent: false, ink: EditorInk(scheme))
      TreeTwistie(open: isDirectory ? false : nil)
      Color.clear.frame(width: Theme.Layout.editorFileIcon, height: Theme.Layout.editorFileIcon)
        .padding(.trailing, Theme.Layout.editorTreeIconGap)
      TextField("", text: Binding(get: { tree.newEntry?.name ?? "" }, set: tree.setNewName))
        .textFieldStyle(.plain)
        .font(Font.theme.editorTreeRow)
        .foregroundStyle(Color.theme.editorText)
        .tint(Color.theme.accentPrimary)
        .lineLimit(1)
        .focused(focus, equals: .input(generation: generation))
        .onSubmit { tree.commitNew() }
        .onKeyPress(.escape) {
          tree.cancelNew(generation)
          return .handled
        }
        .onAppear {
          if shell.inlineInputMayTakeFocus() {
            focus.wrappedValue = .input(generation: generation)
          }
        }
    }
    .padding(.leading, Theme.Layout.editorTreeRowLeading)
    .padding(.trailing, Theme.Layout.editorTreeRowTrailing)
    .frame(height: Theme.Layout.editorRow)
  }
}

/// 深さぶんの字下げの線（1 段 12。1px の線を、親のフォルダのシェブロンの中央の真下に引く。`accent` なら accent の色、ほかは
/// hairline .08）。
struct TreeGuides: View {
  let depth: Int
  let accent: Bool
  let ink: EditorInk

  var body: some View {
    ForEach(0..<depth, id: \.self) { _ in
      Rectangle()
        .fill(accent ? Color.theme.accentPrimary : ink.hairline(Theme.Opacity.editorTreeGuide))
        .frame(width: Theme.Stroke.hairline)
        .padding(.leading, Theme.Layout.editorTreeGuideOffset)
        .frame(width: Theme.Layout.editorTreeIndent, alignment: .leading)
        .frame(maxHeight: .infinity)
    }
  }
}

/// シェブロンの枠 16 と右の空き 2。`open` が nil（ファイルの行）なら空き。
struct TreeTwistie: View {
  let open: Bool?

  var body: some View {
    Group {
      if let open {
        TreeChevron(
          open: open, size: Theme.Layout.editorTreeChevron, color: Color.theme.editorMuted)
      } else {
        Color.clear
      }
    }
    .frame(width: Theme.Layout.editorTreeTwistie)
    .padding(.trailing, Theme.Layout.editorTreeTwistieGap)
  }
}

extension FileTree.Row {
  var badge: GitStatus.Badge? {
    if case .file(_, let badge, _) = kind { return badge }
    return nil
  }

  /// 開いている文書の印（開いていなければ nil）。
  var mark: EditorItemListRow.Mark? {
    if case .file(_, _, let mark) = kind { return mark }
    return nil
  }
}

extension GitStatus.Badge {
  var label: String {
    switch self {
    case .modified: return "M"
    case .added: return "A"
    case .deleted: return "D"
    case .untracked: return "U"
    case .conflicted: return "C"
    }
  }

  /// 状態の字の色。M は git の変更、A / U は git の追加、D は差分の削除、競合は失敗の色。
  var color: Color { Color(nsColor: ink) }

  /// 状態の字の色（`color` の NSColor 版。見出しの絵が使う）。
  var ink: NSColor {
    switch self {
    case .modified: return Theme.Color.diffModified
    case .added, .untracked: return Theme.Color.diffAdded
    case .deleted: return Theme.Color.diffRemoved
    case .conflicted: return Theme.Color.danger
    }
  }
}
