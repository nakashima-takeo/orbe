import AppKit
import OrbeEditorCore

/// PR のコメントの絵の見え方——返信欄と編集の欄の見え方・行の頭のコメントの印・短い字の組みと幅の覚え・相対時刻の文の覚え。
@MainActor
enum PrCommentStyle {
  static let field = ZoneTextField.Style(
    font: Theme.Typography.editorPrReplyField, lineHeight: Theme.Typography.editorPrReplyFieldLine,
    textColor: Theme.Color.textPrimary, caretColor: Theme.Color.accentBright,
    selectionColor: Theme.Color.editorPrFieldSelection,
    inactiveSelectionColor: Theme.Color.editorPrFieldSelectionInactive)

  /// 編集の欄の入力欄の見え方（字 12.5・行の高さ 20）。
  static let editField = ZoneTextField.Style(
    font: Theme.Typography.editorPrEditField, lineHeight: Theme.Typography.editorPrEditFieldLine,
    textColor: Theme.Color.textPrimary, caretColor: Theme.Color.accentBright,
    selectionColor: Theme.Color.editorPrFieldSelection,
    inactiveSelectionColor: Theme.Color.editorPrFieldSelectionInactive)

  /// 行の頭のコメントの印——頭の列 24・線 3（accent の α .55）と、ポインタの下の行の ＋（16×16・角丸 4・地 accent・中の ＋
  /// 10、線 1.5）。引いている範囲は、書いている範囲の上書き。
  nonisolated(unsafe) static let leadingMark: LeadingMark = {
    let size = Theme.Layout.editorPrMarkButton
    return LeadingMark(
      width: Theme.Layout.editorPrMarkColumn, lineWidth: Theme.Layout.editorPrMarkLineWidth,
      lineColor: Theme.Color.editorPrMarkLine, size: CGSize(width: size, height: size),
      image: markImage(), dragOverride: DiffStyle.draftOverride)
  }()

  private nonisolated static func markImage() -> NSImage {
    let size = Theme.Layout.editorPrMarkButton
    return NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
      Theme.Color.accentPrimary.setFill()
      let radius = Theme.Layout.editorPrMarkButtonRadius
      NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
      let half = Theme.Layout.editorPrMarkPlus / 2
      let path = NSBezierPath()
      path.move(to: CGPoint(x: rect.midX, y: rect.midY - half))
      path.line(to: CGPoint(x: rect.midX, y: rect.midY + half))
      path.move(to: CGPoint(x: rect.midX - half, y: rect.midY))
      path.line(to: CGPoint(x: rect.midX + half, y: rect.midY))
      path.lineWidth = Theme.Layout.editorPrMarkPlusStroke
      path.lineCapStyle = .round
      Theme.Color.accentCheckStroke.setStroke()
      path.stroke()
      return true
    }
  }

  /// 字の連なり 1 つを 1 行に組む（折り返さない）。スレッドの絵の、描き直しのたびに作り直す層の字は、ここだけで組む。
  static func line(_ string: String, _ font: NSFont) -> ZoneTextLayout.TypesetLine {
    typesetCount += 1
    return ZoneTextLayout.line([ZoneTextRun(string, font: font, color: .black)])
  }

  /// `line` が字を組んだ回数（計測）。
  private(set) static var typesetCount = 0

  /// 字の連なり 1 つの幅（行末の空白を除く）。字と字体ごとに、最近使ったものを覚える——ホバーや打鍵の描き直しのたびに
  /// 字を組まない。
  static func width(_ string: String, _ font: NSFont) -> CGFloat {
    widths.value(for: TextKey(string, font)) { line(string, font).width }
  }

  /// 覚えの鍵——字の連なりと字体。
  struct TextKey: Hashable {
    let string: String
    let font: String
    let size: CGFloat

    init(_ string: String, _ font: NSFont) {
      self.string = string
      self.font = font.fontName
      size = font.pointSize
    }
  }

  private static var widths = RecentMemo<TextKey, CGFloat>(limit: 1024)

  /// 時刻 `date` の、今から見た相対時刻の文（「12分前」）。経った分の数と言語ごとに、最近使ったものを覚える——描き直しの
  /// たびに文を組み立てない。
  static func ago(_ date: Date, _ language: Language) -> String {
    let now = Date()
    let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
    return agos.value(for: AgoKey(minutes: minutes, language: language)) {
      ElapsedText.ago(date, now: now, language: language)
    }
  }

  private struct AgoKey: Hashable {
    let minutes: Int
    let language: Language
  }

  private static var agos = RecentMemo<AgoKey, String>(limit: 256)

  /// 高さ `height` の行の中で、字を縦の中央に置く基線（CSS の行の半分の余白と同じ）。
  nonisolated static func baseline(top: CGFloat, height: CGFloat, font: NSFont) -> CGFloat {
    top + (height - (font.ascender - font.descender)) / 2 + font.ascender
  }
}
