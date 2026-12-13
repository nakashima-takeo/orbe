import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

/// ブランチの行（`.ovb`。部品の間 8・mono 11.5・muted）: head ブランチの札 → ベースのブランチの札・手元とのずれ・区切り・「説明を
/// 表示」。幅に収まらないときは、まずブランチの名前の中ほどを省く。名前を読める下限（上のバーの札と同じ字数）まで縮めても
/// 入らなければ、ずれを次の行（ブランチの行との間 8）へ送って折り返す。それでも入らない部品は、行の右端で切れる。
@MainActor
struct Branches {
  let head: PrOverviewValue.Head
  let hovered: PrOverviewControl?
  let width: CGFloat
  let l10n: LocalizationStore
  var elements: [ZoneElement] = []

  private var font: NSFont { Fonts.editorPrOverviewMeta }
  private var gap: CGFloat { Size.editorPrOverviewMetaGap }

  init(
    head: PrOverviewValue.Head, hovered: PrOverviewControl?, width: CGFloat, l10n: LocalizationStore
  ) {
    self.head = head
    self.hovered = hovered
    self.width = width
    self.l10n = l10n
  }

  /// 上端 `top` から置き、下端を返す。
  mutating func place(top: CGFloat) -> CGFloat {
    let drift = head.drift.map { PrPanelText.drift($0, l10n) }
    let toggle = head.descriptionOpen.map {
      l10n.string($0 ? .editorPrHideDescription : .editorPrShowDescription)
    }
    let toggleWidth = toggle.map {
      Strip.separatorWidth + gap + Strip.buttonWidth($0, trailing: true)
    }
    let fixed = chipsFixedWidth + (toggleWidth.map { gap + $0 } ?? 0)
    let driftWidth = drift.map { gap + Size.editorPrOverviewDriftLeading + driftNoteWidth($0) }
    let prefix = Theme.Layout.editorBarChipReadablePrefix
    let sampled = [head.headRef, head.baseRef].map {
      min(width(of: $0), width(of: ReadableName.sample($0, prefix: prefix)))
    }
    let oneLine = fixed + (driftWidth ?? 0) + sampled.reduce(0, +) <= self.width
    let rowHeight = Size.editorPrBranchChip
    var strip = Strip(top: top, height: rowHeight, right: self.width)
    let names = allot(
      room: self.width - fixed - (oneLine ? driftWidth ?? 0 : 0),
      floors: oneLine
        ? sampled
        : [head.headRef, head.baseRef].map { width(of: ReadableName.floor($0, prefix: prefix)) },
      prefix: prefix)
    strip.chip(names[0], glyph: PrOverviewGlyphs.branch)
    strip.gap(gap)
    strip.glyph(PrOverviewGlyphs.arrow, size: Size.editorPrOverviewGlyph)
    strip.gap(gap)
    strip.chip(names[1], glyph: nil)
    if oneLine, let drift, let inSync = head.drift.map({ $0 == .inSync }) {
      strip.gap(gap + Size.editorPrOverviewDriftLeading)
      strip.driftNote(drift, inSync: inSync)
    }
    if let toggle {
      strip.gap(gap)
      strip.separator()
      strip.gap(gap)
      strip.button(
        .description, toggle, trailing: PrOverviewGlyphs.chevronDown, filled: false,
        lit: hovered == .description)
    }
    elements = strip.elements
    var bottom = top + rowHeight
    if !oneLine, let drift, let inSync = head.drift.map({ $0 == .inSync }) {
      bottom += Size.editorPrOverviewDriftTop
      bottom = wrappedDrift(drift, inSync: inSync, top: bottom)
    }
    return bottom
  }

  /// 札 2 つと矢印の、名前を除く幅。
  private var chipsFixedWidth: CGFloat {
    let pad = Size.editorPrBranchChipPadX * 2
    return pad + Size.editorPrOverviewGlyph + Size.editorPrOverviewChipGlyphGap + gap
      + Size.editorPrOverviewGlyph + gap + pad
  }

  private func width(of string: String) -> CGFloat { PrCommentStyle.width(string, font) }

  private func driftNoteWidth(_ text: String) -> CGFloat {
    Size.editorPrOverviewGlyph + Size.editorPrOverviewChipGlyphGap + width(of: text)
  }

  /// 名前 2 つを幅 `room` に収めた文字列（それぞれ、下限の幅 `floors` より縮めない）。先に各名前の下限（または全幅の
  /// 小さい方）を確保し、残った幅を不足分へ配分する（短い名前は全部を出し、残りを長い名前へ回す）。
  private func allot(room: CGFloat, floors: [CGFloat], prefix: Int) -> [String] {
    let names = [head.headRef, head.baseRef]
    let full = names.map(width(of:))
    guard full[0] + full[1] > room else { return names }
    let base = [min(full[0], floors[0]), min(full[1], floors[1])]
    let extra = max(0, room - base[0] - base[1])
    let need = [max(0, full[0] - base[0]), max(0, full[1] - base[1])]
    let half = extra / 2
    let share: [CGFloat] =
      if need[0] <= half {
        [need[0], min(need[1], extra - need[0])]
      } else if need[1] <= half {
        [min(need[0], extra - need[1]), need[1]]
      } else {
        [half, half]
      }
    return names.indices.map { index in
      guard share[index] < need[index] else { return names[index] }
      let target = base[index] + share[index]
      return ReadableName.middleTruncated(names[index], font: font, width: target, prefix: prefix)
    }
  }

  /// 次の行のずれの文（上端 `top`。印は文の 1 行目と同じ高さに置き、文は印の右で折り返す）。下端を返す。
  private mutating func wrappedDrift(_ text: String, inSync: Bool, top: CGFloat) -> CGFloat {
    let color = inSync ? Ink.success : Ink.editorCaution
    let glyph = Size.editorPrOverviewGlyph
    let left = glyph + Size.editorPrOverviewChipGlyphGap
    let lineHeight = ceil(font.ascender - font.descender + font.leading)
    let lines = PrCommentStyle.wrapped(text, font, width: max(1, width - left))
    elements.append(
      .image(
        ZoneImage(
          frame: CGRect(x: 0, y: top + (lineHeight - glyph) / 2, width: glyph, height: glyph),
          image: inSync ? PrOverviewGlyphs.inSync : PrOverviewGlyphs.caution)))
    for (index, line) in lines.enumerated() {
      elements.append(
        .text(
          ZoneTextLine(
            origin: CGPoint(
              x: left,
              y: PrCommentStyle.baseline(
                top: top + CGFloat(index) * lineHeight, height: lineHeight, font: font)),
            runs: [ZoneTextRun(line, font: font, color: color)])))
    }
    return top + CGFloat(max(1, lines.count)) * lineHeight
  }
}

/// 名前を読める形に省く（上のバーの札 `EditorReadableName` と同じ決まり）。
enum ReadableName {
  /// 中ほどを省いた見本——先頭と末尾の `prefix` 字と「…」。
  static func sample(_ name: String, prefix: Int) -> String {
    String(name.prefix(prefix)) + "…" + String(name.suffix(prefix))
  }

  /// 読める下限——先頭の `prefix` 字と「…」（ほとんど縮まない長さなら、名前の全体）。
  static func floor(_ name: String, prefix: Int) -> String {
    name.count > prefix + 1 ? String(name.prefix(prefix)) + "…" : name
  }

  /// `name` を幅 `width` に収めた、中ほどを省いた文字列（先頭と末尾の文字数は、先頭が多いか同じ）。全文が収まらず、見本
  /// （先頭と末尾の `prefix` 字と「…」）も入らない幅では、中略せず読める下限（先頭 `prefix` 字と「…」）を返す。
  @MainActor
  static func middleTruncated(_ name: String, font: NSFont, width: CGFloat, prefix: Int) -> String {
    guard PrCommentStyle.width(name, font) > width else { return name }
    let minKept = prefix * 2
    let characters = Array(name)
    let floor = Self.floor(name, prefix: prefix)
    guard characters.count > minKept else { return floor }
    guard PrCommentStyle.width(sample(name, prefix: prefix), font) <= width else { return floor }
    let shaped = { (kept: Int) in
      String(characters.prefix((kept + 1) / 2)) + "…" + String(characters.suffix(kept / 2))
    }
    var low = minKept
    var high = characters.count - 1
    while low < high {
      let mid = (low + high + 1) / 2
      if PrCommentStyle.width(shaped(mid), font) <= width { low = mid } else { high = mid - 1 }
    }
    return shaped(low)
  }
}
