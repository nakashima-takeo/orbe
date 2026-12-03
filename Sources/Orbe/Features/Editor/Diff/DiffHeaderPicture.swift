import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

/// 差分のファイルの見出しの絵（`ZonePicture`。テキスト面が描く描画の値）を、値・ホバー・幅から組む純関数。デザインの見本の `.fh`——高さ 36（下端の hairline を
/// 含む）、背景は `surfaceInk` の α .10。左から、（一覧だけ）折りたたみのトグル・（PR だけ）確認済みのチェック・ファイルの
/// アイコン・パス（フォルダは頭から省く）・（新しい側の文書に印があれば）印の丸・状態の文字・追加と削除の行数・区切り線・
/// （PR だけ）「確認済みにする」とそのキーキャップ v・「ファイルを開く」。部品は左から間隔 8 で詰めて並べ、右に余りを残す。一覧の先頭でない
/// 見出しは、上端にも罫線を引く。
@MainActor
enum DiffHeaderPicture {
  static func compose(_ value: DiffHeaderValue, hovered: DiffHeaderControl?, width: CGFloat)
    -> ZonePicture
  {
    let height = Size.editorDiffHeader
    let line = Theme.Stroke.hairline
    let rule = EditorStyle.hairline(Theme.Opacity.editorDiffHeaderLine)
    var elements: [ZoneElement] = [
      .box(
        ZoneBox(
          frame: CGRect(x: 0, y: 0, width: width, height: height - line),
          fill: Ink.surfaceInk.withAlphaComponent(Theme.Opacity.editorDiffHeaderGround))),
      .box(ZoneBox(frame: CGRect(x: 0, y: height - line, width: width, height: line), fill: rule)),
    ]
    if value.rulesTop {
      elements.append(
        .box(ZoneBox(frame: CGRect(x: 0, y: 0, width: width, height: line), fill: rule)))
    }
    let top = value.rulesTop ? line : 0
    var row = Row(
      top: top, height: height - line - top, hovered: hovered, language: value.language,
      elements: elements)
    row.x =
      value.isPullRequest ? Size.editorDiffHeaderLeadingPullRequest : Size.editorDiffHeaderLeading
    row.compose(value, right: width - Size.editorDiffHeaderTrailing)
    return ZonePicture(height: height, layers: [(.zero, ZoneLayer(elements: row.elements))])
  }

  /// 見出しの帯の中の 1 行（縦の範囲 `top`〜`top + height`）を、左から詰めて組む。
  @MainActor
  private struct Row {
    let top: CGFloat
    let height: CGFloat
    let hovered: DiffHeaderControl?
    let language: Language
    var elements: [ZoneElement]
    var x: CGFloat = 0

    var mid: CGFloat { top + height / 2 }

    mutating func compose(_ value: DiffHeaderValue, right: CGFloat) {
      let header = value.header
      let gap = Size.editorDiffHeaderGap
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
      let trail = trailingWidth(value)
      path(header, room: right - x - trail)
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
      x += gap + Size.editorDiffHeaderDividerInset
      let divider = Size.editorDiffHeaderDivider
      elements.append(
        .box(
          ZoneBox(
            frame: CGRect(
              x: x, y: mid - divider / 2, width: Theme.Stroke.hairline, height: divider),
            fill: EditorStyle.hairline(Theme.Opacity.editorDiffHeaderDivider))))
      x += Theme.Stroke.hairline + Size.editorDiffHeaderDividerInset
      if let viewed = header.viewed {
        x += gap
        textButton(
          .viewed, L10n.string(viewed ? .editorPrUnmarkViewed : .editorPrMarkViewed, language),
          glyph: nil, keyCap: "v", enabled: true)
      }
      x += gap
      textButton(
        .openFile, L10n.string(.editorScmOpenFile, language), glyph: DiffHeaderGlyphs.openFile,
        keyCap: nil, enabled: header.canOpenFile)
    }

    /// パスより右の部品の幅（パスに残す幅を決める）。
    private func trailingWidth(_ value: DiffHeaderValue) -> CGFloat {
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
      width += gap + Size.editorDiffHeaderDividerInset * 2 + Theme.Stroke.hairline
      if let viewed = header.viewed {
        width +=
          gap
          + Self.buttonWidth(
            L10n.string(viewed ? .editorPrUnmarkViewed : .editorPrMarkViewed, language),
            glyph: false, keyCap: "v")
      }
      width +=
        gap + Self.buttonWidth(L10n.string(.editorScmOpenFile, language), glyph: true, keyCap: nil)
      return width
    }

    /// 折りたたみのトグル（18×18・角丸 4。ホバーで `surfaceInk` の α .08 の背景）。シェブロンは開いていれば下向き、畳んでいれば右向き。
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

    /// 確認済みのチェック（14×14・角丸 3。オンなら背景が accent でチェックマーク、オフなら沈んだ背景に枠）。ヒット領域は周囲に 3 広い。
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

    /// パス（mono 12）: フォルダは editor.muted で、`room` に収まらなければ頭から省く。ファイル名は semibold・text.primary で省かない。
    private mutating func path(_ header: DiffFileHeader, room: CGFloat) {
      let nameFont = Fonts.editorDiffHeaderName
      let nameWidth = DiffHeaderPicture.width(header.name, nameFont)
      let folder = DiffHeaderPicture.headTruncated(
        header.folder, font: Fonts.editorDiffHeaderPath, width: room - nameWidth)
      label(folder, Fonts.editorDiffHeaderPath, Ink.editorMuted, x: x)
      x += DiffHeaderPicture.width(folder, Fonts.editorDiffHeaderPath)
      label(header.name, nameFont, Ink.textPrimary, x: x)
      x += nameWidth
    }

    /// 文書の印の丸（未保存は primary、ディスク上で変更された場合は caution）。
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

    /// 追加と削除の行数（mono 11）: `+追加`（diffAdded）と `−削除`（diffRemoved）。0 の側は出さない。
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

    /// テキストボタン（エディター面の `EditorTextButton` と同じ形——高さ 22・左右の余白 7・角丸 6・フォントサイズ 11.5。前にアイコン 14 と間隔 5、後ろに
    /// 間隔 11 とキーキャップ）。ホバーで `surfaceInk` の α .08 の背景と primary の文字色。無効状態は全体を薄め、ヒット領域を置かない。
    private mutating func textButton(
      _ control: DiffHeaderControl, _ title: String, glyph: DiffHeaderGlyphs.Set?, keyCap: String?,
      enabled: Bool
    ) {
      let width = Self.buttonWidth(title, glyph: glyph != nil, keyCap: keyCap)
      let height = Size.editorTextButton
      let rect = CGRect(x: x, y: mid - height / 2, width: width, height: height)
      let lit = enabled && hovered == control
      if lit {
        elements.append(
          .box(
            ZoneBox(
              frame: rect, radius: .init(Size.editorTextButtonRadius),
              fill: Ink.surfaceInk.withAlphaComponent(Theme.Opacity.editorTextButtonFill))))
      }
      var left = rect.minX + Size.editorTextButtonPadX
      if let glyph {
        let side = Size.editorTextButtonGlyph
        elements.append(
          .image(
            ZoneImage(
              frame: CGRect(x: left, y: rect.midY - side / 2, width: side, height: side),
              image: enabled ? (lit ? glyph.lit : glyph.normal) : glyph.disabled)))
        left += side + Size.editorTextButtonGap
      }
      let font = Fonts.editorTextButton
      let ink = lit ? Ink.textPrimary : Ink.textSecondary
      label(
        title, font, enabled ? ink : EditorStyle.scaledAlpha(ink, Theme.Opacity.disabled), x: left)
      left += DiffHeaderPicture.width(title, font)
      if let keyCap {
        left += Size.editorTextButtonKeyGap
        let capWidth = Self.keyCapWidth(keyCap)
        let capHeight = Size.editorKeyCap
        let cap = CGRect(x: left, y: rect.midY - capHeight / 2, width: capWidth, height: capHeight)
        elements.append(
          .box(
            ZoneBox(
              frame: cap, radius: .init(Size.editorKeyCapRadius),
              fill: Ink.surfaceInk.withAlphaComponent(Theme.Opacity.editorKeyCap))))
        let capFont = Fonts.editorKeyCap
        label(
          keyCap, capFont, Ink.textSecondary,
          x: cap.midX - DiffHeaderPicture.width(keyCap, capFont) / 2, top: cap.minY,
          height: capHeight)
      }
      if enabled { elements.append(.button(ZoneButton(id: control, frame: rect))) }
      x += width
    }

    private static func buttonWidth(_ title: String, glyph: Bool, keyCap: String?) -> CGFloat {
      var width =
        Size.editorTextButtonPadX * 2 + DiffHeaderPicture.width(title, Fonts.editorTextButton)
      if glyph { width += Size.editorTextButtonGlyph + Size.editorTextButtonGap }
      if let keyCap { width += Size.editorTextButtonKeyGap + keyCapWidth(keyCap) }
      return width
    }

    /// キーキャップの幅（文字と左右の余白 4。最小 18）。
    private static func keyCapWidth(_ key: String) -> CGFloat {
      max(
        Size.editorKeyCap,
        DiffHeaderPicture.width(key, Fonts.editorKeyCap) + Size.editorKeyCapPadX * 2)
    }

    /// テキストの行（縦位置は、指定が無ければ見出しの行の中央）。
    private mutating func label(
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

  /// 文字列 1 つの幅。
  static func width(_ string: String, _ font: NSFont) -> CGFloat {
    string.isEmpty ? 0 : PrCommentStyle.width(string, font)
  }

  /// `string` が幅 `width` に収まらなければ、頭を省いて「…」を前に付ける。残すのは、「…」を付けた幅が `width` に収まる、
  /// いちばん長い末尾（書記素クラスタの境界で切る）。1 字も残せなければ「…」だけ、「…」も収まらなければ空の文字列。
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

/// 見出しの絵に置く画像。外観に合わせた色は、テキスト面が描くときに今の外観の色へ解決する。テキスト面は同じ参照の画像を
/// 描いたものとして使い回すので、同じ見た目には同じ参照を渡す。
@MainActor
enum DiffHeaderGlyphs {
  /// テキストボタンのアイコンの 3 つの状態——通常・ホバー・無効。
  struct Set {
    let normal: NSImage
    let lit: NSImage
    let disabled: NSImage
  }

  static let openFile = Set(
    normal: EditorGlyphs.image(
      EditorGlyphs.openFile, size: Theme.Layout.editorTextButtonGlyph,
      color: Theme.Color.textSecondary),
    lit: EditorGlyphs.image(
      EditorGlyphs.openFile, size: Theme.Layout.editorTextButtonGlyph,
      color: Theme.Color.textPrimary),
    disabled: EditorGlyphs.image(
      EditorGlyphs.openFile, size: Theme.Layout.editorTextButtonGlyph,
      color: EditorStyle.scaledAlpha(Theme.Color.textSecondary, Theme.Opacity.disabled)))

  /// 確認済みのチェックのチェックマーク（10×10・accent の上の色）。
  static let checkSize: CGFloat = 10
  static let check = EditorGlyphs.image(
    EditorGlyphs.checkboxCheck, size: checkSize, color: Theme.Color.accentCheckStroke)

  /// 折りたたみのシェブロン（デザインの見本の `M4 5.5l3 3 3-3`。viewBox 14・線 1.4・線端と接合部は round・editor.muted）。開いていれば下向き、
  /// 畳んでいれば −90° 回して右向き。
  static let chevronOpen = chevron(collapsed: false)
  static let chevronCollapsed = chevron(collapsed: true)

  private static func chevron(collapsed: Bool) -> NSImage {
    let side = Theme.Layout.editorDiffHeaderChevron
    return NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
      let k = rect.width / 14
      let points: [(CGFloat, CGFloat)] =
        collapsed ? [(5.5, 4), (8.5, 7), (5.5, 10)] : [(4, 5.5), (7, 8.5), (10, 5.5)]
      let path = NSBezierPath()
      path.move(to: CGPoint(x: points[0].0 * k, y: points[0].1 * k))
      for point in points.dropFirst() { path.line(to: CGPoint(x: point.0 * k, y: point.1 * k)) }
      path.lineWidth = Theme.Layout.editorDiffHeaderChevronStroke * k
      path.lineCapStyle = .round
      path.lineJoinStyle = .round
      Theme.Color.editorMuted.setStroke()
      path.stroke()
      return true
    }
  }
}
