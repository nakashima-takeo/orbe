import AppKit
import OrbeEditorCore

@MainActor
enum PrCommentStyle {
  static let field = ZoneTextField.Style(
    font: Theme.Typography.editorPrReplyField, lineHeight: Theme.Typography.editorPrReplyFieldLine,
    textColor: Theme.Color.textPrimary, caretColor: Theme.Color.accentBright,
    selectionColor: Theme.Color.editorPrFieldSelection,
    inactiveSelectionColor: Theme.Color.editorPrFieldSelectionInactive)

  static let editField = ZoneTextField.Style(
    font: Theme.Typography.editorPrEditField, lineHeight: Theme.Typography.editorPrEditFieldLine,
    textColor: Theme.Color.textPrimary, caretColor: Theme.Color.accentBright,
    selectionColor: Theme.Color.editorPrFieldSelection,
    inactiveSelectionColor: Theme.Color.editorPrFieldSelectionInactive)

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

  static func spinner(_ kind: PrComposerButton.Kind) -> NSImage {
    switch kind {
    case .primary: primarySpinner
    case .secondary: secondarySpinner
    case .plain: plainSpinner
    }
  }

  private static let primarySpinner = spinnerImage(Theme.Color.onAccent)
  private static let secondarySpinner = spinnerImage(Theme.Color.textPrimary)
  private static let plainSpinner = spinnerImage(Theme.Color.textSecondary)

  private static func spinnerImage(_ color: NSColor) -> NSImage {
    let size = Theme.Layout.editorPrSpinner
    return NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
      let stroke = Theme.Layout.editorPrSpinnerStroke
      let path = NSBezierPath()
      path.appendArc(
        withCenter: CGPoint(x: rect.midX, y: rect.midY), radius: (rect.width - stroke) / 2,
        startAngle: 0, endAngle: 270)
      path.lineWidth = stroke
      EditorStyle.scaledAlpha(color, Theme.Opacity.disabled).setStroke()
      path.stroke()
      return true
    }
  }

  static func line(_ string: String, _ font: NSFont) -> ZoneTextLayout.TypesetLine {
    typesetCount += 1
    return ZoneTextLayout.line([ZoneTextRun(string, font: font, color: .black)])
  }

  private(set) static var typesetCount = 0

  static func width(_ string: String, _ font: NSFont) -> CGFloat {
    widths.value(for: TextKey(string, font)) { line(string, font).width }
  }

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

  static func wrapped(_ string: String, _ font: NSFont, width: CGFloat) -> [String] {
    wraps.value(for: WrapKey(text: TextKey(string, font), width: width)) {
      typesetCount += 1
      let source = string as NSString
      let typeset = ZoneTextLayout.typeset(
        ZoneStyledText([(string, ZoneTextStyle(font: font, color: .black))]), width: width)
      return typeset.lines.map {
        source.substring(with: $0.range).trimmingCharacters(in: .newlines)
      }
    }
  }

  private struct WrapKey: Hashable {
    let text: TextKey
    let width: CGFloat
  }

  private static var wraps = RecentMemo<WrapKey, [String]>(limit: 64)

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

  nonisolated static func baseline(top: CGFloat, height: CGFloat, font: NSFont) -> CGFloat {
    top + (height - (font.ascender - font.descender)) / 2 + font.ascender
  }
}
