import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

@MainActor
enum DiffHeaderPicture {
  static func compose(
    _ value: DiffHeaderValue, hovered: DiffHeaderControl?, width: CGFloat,
    discardBlocked: Bool = false
  )
    -> ZonePicture
  {
    let height = Size.editorDiffHeader
    let line = Theme.Stroke.hairline
    let isStaged = value.stageState?.isFullyStaged == true
    let ground =
      isStaged
      ? Ink.editorDiffHeaderStagedGround
      : Ink.surfaceInk.withAlphaComponent(Theme.Opacity.editorDiffHeaderGround)
    let rule =
      isStaged
      ? Ink.editorDiffHeaderStagedLine
      : EditorStyle.hairline(Theme.Opacity.editorDiffHeaderLine)
    var elements: [ZoneElement] = [
      .box(ZoneBox(frame: CGRect(x: 0, y: 0, width: width, height: height - line), fill: ground)),
      .box(ZoneBox(frame: CGRect(x: 0, y: height - line, width: width, height: line), fill: rule)),
    ]
    if value.rulesTop {
      elements.append(
        .box(ZoneBox(frame: CGRect(x: 0, y: 0, width: width, height: line), fill: rule)))
    }
    let top = value.rulesTop ? line : 0
    var row = DiffHeaderRow(
      top: top, height: height - line - top, hovered: hovered, discardBlocked: discardBlocked,
      language: value.language, elements: elements)
    row.x =
      value.style == .review
      ? Size.editorDiffHeaderLeadingPullRequest : Size.editorDiffHeaderLeading
    row.compose(value, right: width - Size.editorDiffHeaderTrailing)
    return ZonePicture(height: height, layers: [(.zero, ZoneLayer(elements: row.elements))])
  }
}

extension DiffHeaderPicture {
  static func width(_ string: String, _ font: NSFont) -> CGFloat {
    string.isEmpty ? 0 : PrCommentStyle.width(string, font)
  }

  static func headTruncated(_ string: String, font: NSFont, width: CGFloat) -> String {
    guard self.width(string, font) > width else { return string }
    let starts = Array(string.indices)
    let fits = { (start: Int) in self.width("…" + string[starts[start]...], font) <= width }
    var low = 1
    var high = starts.count
    while low < high {
      let mid = (low + high) / 2
      if fits(mid) { high = mid } else { low = mid + 1 }
    }
    if low < starts.count { return "…" + string[starts[low]...] }
    return self.width("…", font) <= width ? "…" : ""
  }
}

@MainActor
struct DiffHeaderRow {
  let top: CGFloat
  let height: CGFloat
  let hovered: DiffHeaderControl?
  let discardBlocked: Bool
  let language: Language
  var elements: [ZoneElement]
  var x: CGFloat = 0

  var mid: CGFloat { top + height / 2 }

  mutating func compose(_ value: DiffHeaderValue, right: CGFloat) {
    let header = value.header
    let gap = Size.editorDiffHeaderGap
    if case .back(let back) = value.navigation {
      backButton(back)
      x += gap
      divider()
      x += gap
    }
    if let collapsed = value.collapsed {
      toggle(collapsed: collapsed)
      x += gap
    }
    if let viewed = header.viewed {
      check(viewed)
      x += gap
    }
    let icon = Size.editorDiffHeaderFileIcon
    if let image = FileIcons.adaptiveImage(forFile: header.name) {
      elements.append(
        .image(
          ZoneImage(
            frame: CGRect(x: x, y: mid - icon / 2, width: icon, height: icon), image: image)))
    }
    x += icon + gap
    let trailing = trailingItems(for: value)
    let trail = metaWidth(value) + (trailing.items.isEmpty ? 0 : gap + trailingWidth(trailing))
    path(header, room: right - x - trail, links: value.navigation == .path)
    if header.mark == .unsaved || header.mark == .diskChanged {
      x += gap - 2
      dot(header.mark)
    }
    if let badge = header.badge {
      x += gap
      let font = Fonts.editorDiffHeaderBadge
      let slot = Size.editorDiffHeaderBadge
      label(
        badge.label, font, badge.ink,
        x: x + (slot - DiffHeaderPicture.width(badge.label, font)) / 2)
      x += slot
    }
    if let counts = value.lineCounts, counts.added > 0 || counts.deleted > 0 {
      x += gap
      lineCounts(counts)
    }
    place(trailing, right: right)
  }

  mutating func divider(inset: CGFloat = Size.editorDiffHeaderDividerInset) {
    x += inset
    let height = Size.editorDiffHeaderDivider
    elements.append(
      .box(
        ZoneBox(
          frame: CGRect(x: x, y: mid - height / 2, width: Theme.Stroke.hairline, height: height),
          fill: EditorStyle.hairline(Theme.Opacity.editorDiffHeaderDivider))))
    x += Theme.Stroke.hairline + inset
  }

  private func metaWidth(_ value: DiffHeaderValue) -> CGFloat {
    let header = value.header
    let gap = Size.editorDiffHeaderGap
    var width: CGFloat = 0
    if header.mark == .unsaved || header.mark == .diskChanged {
      width += gap - 2 + Size.editorDiffHeaderDot
    }
    if header.badge != nil { width += gap + Size.editorDiffHeaderBadge }
    if let counts = value.lineCounts, counts.added > 0 || counts.deleted > 0 {
      width += gap + Self.lineCountsWidth(counts)
    }
    return width
  }

  private mutating func toggle(collapsed: Bool) {
    let side = Size.editorDiffHeaderToggle
    let rect = CGRect(x: x, y: mid - side / 2, width: side, height: side)
    if hovered == .toggle {
      elements.append(
        .box(
          ZoneBox(
            frame: rect, radius: .init(Size.editorDiffHeaderToggleRadius),
            fill: Ink.surfaceInk.withAlphaComponent(Theme.Opacity.editorTextButtonFill))))
    }
    let chevron = Size.editorDiffHeaderChevron
    elements.append(
      .image(
        ZoneImage(
          frame: CGRect(
            x: rect.midX - chevron / 2, y: rect.midY - chevron / 2, width: chevron,
            height: chevron),
          image: collapsed ? DiffHeaderGlyphs.chevronCollapsed : DiffHeaderGlyphs.chevronOpen)))
    elements.append(.button(ZoneButton(id: DiffHeaderControl.toggle, frame: rect)))
    x += side
  }

  private mutating func check(_ isOn: Bool) {
    let side = Size.editorPrCheckbox
    let rect = CGRect(x: x, y: mid - side / 2, width: side, height: side)
    elements.append(
      .box(
        ZoneBox(frame: rect, radius: 3, fill: isOn ? Ink.accentPrimary : EditorStyle.sunk(0.25))))
    if isOn {
      let mark = DiffHeaderGlyphs.checkSize
      elements.append(
        .image(
          ZoneImage(
            frame: CGRect(
              x: rect.midX - mark / 2, y: rect.midY - mark / 2, width: mark, height: mark),
            image: DiffHeaderGlyphs.check)))
    } else {
      elements.append(
        .box(
          ZoneBox(
            frame: rect, radius: 2.5, stroke: .init(color: EditorStyle.hairline(0.22), width: 1)))
      )
    }
    elements.append(
      .button(ZoneButton(id: DiffHeaderControl.check, frame: rect.insetBy(dx: -3, dy: -3))))
    x += side
  }

  private mutating func path(_ header: DiffFileHeader, room: CGFloat, links: Bool) {
    let start = x
    let nameFont = Fonts.editorDiffHeaderName
    let nameWidth = DiffHeaderPicture.width(header.name, nameFont)
    let folder = DiffHeaderPicture.headTruncated(
      header.folder, font: Fonts.editorDiffHeaderPath, width: room - nameWidth)
    label(folder, Fonts.editorDiffHeaderPath, Ink.editorMuted, x: x)
    x += DiffHeaderPicture.width(folder, Fonts.editorDiffHeaderPath)
    label(header.name, nameFont, Ink.textPrimary, x: x)
    guard links else {
      x += nameWidth
      return
    }
    if hovered == .path {
      let baseline = PrCommentStyle.baseline(top: top, height: height, font: nameFont)
      elements.append(
        .box(
          ZoneBox(
            frame: CGRect(
              x: x, y: baseline + Size.editorDiffHeaderUnderlineOffset, width: nameWidth,
              height: Theme.Stroke.hairline),
            fill: Ink.textPrimary)))
    }
    x += nameWidth
    elements.append(
      .button(
        ZoneButton(
          id: DiffHeaderControl.path,
          frame: CGRect(x: start, y: top, width: x - start, height: height))))
  }

  private mutating func dot(_ mark: EditorItemListRow.Mark) {
    let size = Size.editorDiffHeaderDot
    elements.append(
      .box(
        ZoneBox(
          frame: CGRect(x: x, y: mid - size / 2, width: size, height: size),
          radius: .init(size / 2),
          fill: mark == .diskChanged ? Ink.editorCaution : Ink.textPrimary)))
    x += size
  }

  private mutating func lineCounts(_ counts: GitLineCounts) {
    let font = Fonts.editorDiffHeaderLines
    var first = true
    for (count, prefix, color) in [
      (counts.added, "+", Ink.diffAdded), (counts.deleted, "−", Ink.diffRemoved),
    ] where count > 0 {
      if !first { x += Theme.Space.note }
      first = false
      let text = prefix + count.formatted()
      label(text, font, color, x: x)
      x += DiffHeaderPicture.width(text, font)
    }
  }

  private static func lineCountsWidth(_ counts: GitLineCounts) -> CGFloat {
    let font = Fonts.editorDiffHeaderLines
    let parts = [(counts.added, "+"), (counts.deleted, "−")].filter { $0.0 > 0 }
    return parts.map { DiffHeaderPicture.width($0.1 + $0.0.formatted(), font) }.reduce(0, +)
      + CGFloat(max(0, parts.count - 1)) * Theme.Space.note
  }

  mutating func label(
    _ string: String, _ font: NSFont, _ color: NSColor, x: CGFloat, top: CGFloat? = nil,
    height: CGFloat? = nil
  ) {
    guard !string.isEmpty else { return }
    let baseline = PrCommentStyle.baseline(
      top: top ?? self.top, height: height ?? self.height, font: font)
    elements.append(
      .text(
        ZoneTextLine(
          origin: CGPoint(x: x, y: baseline),
          runs: [ZoneTextRun(string, font: font, color: color)])))
  }
}
