import SwiftUI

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
        Color.clear
          .frame(width: Theme.Layout.editorItemListMark)
          .padding(.trailing, Self.markGap)
      }
      if let badge = row.badge {
        TreeBadgeLabel(badge: badge)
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

  static let markGap =
    Theme.Layout.editorTreeDotGap
    - (Theme.Layout.editorItemListMark - Theme.Layout.editorItemDot) / 2

  private var markTrailing: CGFloat {
    Theme.Layout.editorTreeRowTrailing + Self.markGap
      + (row.badge == nil ? 0 : Theme.Layout.editorTreeBadge)
  }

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

private struct TreeChainName: View {
  let row: FileTree.Row
  let menuTarget: String?
  let shell: EditorShellModel
  @Environment(\.chromeFontResolver) private var fontResolver

  private struct SegmentMark: TextAttribute {
    let index: Int
  }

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

struct TreeBadgeLabel: View {
  let badge: GitStatus.Badge

  var body: some View {
    Text(badge.label)
      .font(Font.theme.editorTreeBadge)
      .foregroundStyle(badge.color)
      .frame(width: Theme.Layout.editorTreeBadge)
  }
}

struct TreeGuides: View {
  let depth: Int
  let accent: Bool
  let ink: EditorInk

  var body: some View {
    // swiftlint:disable:next foreach_index_iteration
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
    switch kind {
    case .file(_, let badge, _), .input(_, _, let badge, _): badge
    case .directory: nil
    }
  }

  var isInput: Bool {
    if case .input = kind { return true }
    return false
  }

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

  var color: Color { Color(nsColor: ink) }

  var ink: NSColor {
    switch self {
    case .modified: return Theme.Color.diffModified
    case .added, .untracked: return Theme.Color.diffAdded
    case .deleted: return Theme.Color.diffRemoved
    case .conflicted: return Theme.Color.danger
    }
  }
}
