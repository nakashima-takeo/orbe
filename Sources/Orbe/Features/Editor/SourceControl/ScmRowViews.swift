import AppKit

/// 変更の列の 1 行（区分の見出し・ファイルの行・注記の行）を描く。文字は CoreText の行で持ち、中身が変わったときだけ組み直す。
/// 行の中のボタンは位置を `control(at:)` で答え、ポインタが乗ったボタンに地を付ける。区分の見出しの行は上下の間隔を含む高さを
/// 持ち、地と中身は間隔を除いた帯（`band`）に描く。
final class ScmRowView: ListRowView {
  struct Button {
    let control: ScmControl
    let glyph: RowGlyphShape
    let isEnabled: Bool
    let help: String
    /// ポインタが行に乗っているときと、行を選んでいるときだけ見せる（見せない間も場所は取る）。
    var hoverOnly = false
  }

  enum Content {
    case allChanges(AllChanges)
    case header(Header)
    case file(File)
    case note(TextLine)
  }

  struct AllChanges {
    let label: TextLine
    let count: TextLine
  }

  struct Header {
    let section: ScmSection
    let label: TextLine
    let count: TextLine
    let buttons: [Button]
  }

  struct File {
    let icon: NSImage?
    let name: TextLine
    let directory: TextLine
    let badge: TextLine
    let badgeKind: GitStatus.Badge
    let buttons: [Button]
  }

  private(set) var content: Content?
  /// 描いている中身の同一性（同じなら組み直さない）。
  private var key: String?

  /// 最初の行を描く前に 1 度だけ要る準備（色の解決・字体の初回の字組み・アイコンの初回の読み込みと描画）。
  static func prepare(for appearance: NSAppearance) {
    FileIcons.prepare(for: appearance)
    _ = RowColors.of(appearance)
    _ = ScmRowColors.of(appearance)
    TextLine.prepare([
      Theme.Typography.editorScmSection, Theme.Typography.editorScmCount,
      Theme.Typography.editorScmFile, Theme.Typography.editorScmPath,
      Theme.Typography.editorScmBadge, Theme.Typography.editorScmNote,
    ])
  }

  func show(_ item: ScmLayout.Item, language: Language, emoji: NSFont?) {
    let key = Self.key(item, language) + (emoji.map { "\u{0}\($0.fontName)" } ?? "")
    guard key != self.key else { return }
    self.key = key
    content = Self.content(item, language, emoji)
    setAccessibilityLabel(Self.label(item, language))
    needsDisplay = true
  }

  // MARK: - 寸法

  /// 地と中身を描く帯——左右に `editorScmListInset`（6）の余白を取り、「すべての変更」は下の間隔を除いた高さ 20、
  /// 区分の見出しは上下の間隔を除いた高さ 22、ほかは行の全高。
  var band: NSRect {
    let inset = Theme.Layout.editorScmListInset
    let width = max(0, bounds.width - inset * 2)
    return switch content {
    case .allChanges:
      NSRect(x: inset, y: 0, width: width, height: Theme.Layout.editorRow)
    case .header(let header):
      NSRect(
        x: inset, y: header.section == .changes ? Theme.Layout.editorScmSectionSpace : 0,
        width: width, height: Theme.Layout.editorScmSectionHead)
    case .file, .note, nil:
      NSRect(x: inset, y: 0, width: width, height: bounds.height)
    }
  }

  /// ボタンの枠（左から並べた順）。見出しは右の余白 4 の内側に右から、ファイルの行は状態の字の列とその前の間 4 の左に右から
  /// 並べる。
  func buttonRects() -> [(Button, NSRect)] {
    let band = self.band
    let buttons: [Button]
    let size: NSSize
    var x: CGFloat
    switch content {
    case .header(let header):
      buttons = header.buttons
      size = NSSize(
        width: Theme.Layout.editorScmBulkWidth, height: Theme.Layout.editorScmBulkHeight)
      x = band.maxX - Theme.Layout.editorScmSectionTrailing
    case .file(let file):
      buttons = file.buttons
      size = NSSize(width: Theme.Layout.editorScmRowButton, height: Theme.Layout.editorScmRowButton)
      x =
        band.maxX - Theme.Layout.editorScmFilePadX - Theme.Layout.editorScmBadge
        - Theme.Layout.editorScmBadgeGap
    case .allChanges, .note, nil:
      return []
    }
    var rects: [(Button, NSRect)] = []
    for button in buttons.reversed() {
      x -= size.width
      rects.append(
        (button, NSRect(origin: NSPoint(x: x, y: band.midY - size.height / 2), size: size)))
      x -= Theme.Layout.editorScmRowButtonGap
    }
    return rects.reversed()
  }

  /// 見せているボタン（ホバーか選択のときだけ見せるボタンは、その間だけ）。
  private func shownButtonRects() -> [(Button, NSRect)] {
    let lit = isHovered || isSelected
    return buttonRects().filter { lit || !$0.0.hoverOnly }
  }

  override func control(at point: NSPoint) -> ListRowControl? {
    shownButtonRects().first { $0.1.contains(point) }.map {
      ListRowControl(id: $0.0.control.rawValue, frame: $0.1, isEnabled: $0.0.isEnabled)
    }
  }

  override func help(at point: NSPoint) -> String? {
    shownButtonRects().first { $0.1.contains(point) }?.0.help
  }

  /// ポインタが乗っている部分が変わったときだけ描き直す（帯の地・ボタンの地）。
  override func pointerDidChange(from old: NSPoint?) {
    let hovered = { (point: NSPoint?) -> (row: Bool, button: Int?) in
      guard let point else { return (false, nil) }
      return (self.band.contains(point), self.buttonRects().firstIndex { $0.1.contains(point) })
    }
    if hovered(old) != hovered(pointer) { needsDisplay = true }
  }

  /// ポインタが帯に乗っている。
  var isHovered: Bool {
    guard let pointer else { return false }
    return band.contains(pointer)
  }

  // MARK: - 描画

  /// 選択の地は帯に角丸 6 で描く。注記の行は選べない。
  override func drawSelection(_ color: CGColor, in context: CGContext) {
    fill(band, radius: Theme.Layout.editorTreeRowRadius, color, in: context)
  }

  override func drawContent(_ colors: RowColors, in context: CGContext) {
    let scm = ScmRowColors.of(effectiveAppearance)
    if isHovered, !isSelected, content.map(Self.hovers) == true {
      fill(band, radius: Theme.Layout.editorTreeRowRadius, scm.rowHover, in: context)
    }
    switch content {
    case .allChanges(let all): draw(all, colors, scm, in: context)
    case .header(let header): draw(header, colors, scm, in: context)
    case .file(let file): draw(file, colors, scm, in: context)
    case .note(let text):
      let band = self.band
      text.draw(
        at: band.minX + Theme.Layout.editorScmNoteLeading, top: snap(Theme.Layout.editorScmNoteTop),
        width: max(0, band.width - Theme.Layout.editorScmNoteLeading), colors.muted, context)
    case nil: break
    }
  }

  private static func hovers(_ content: Content) -> Bool {
    if case .note = content { return false }
    return true
  }
}
