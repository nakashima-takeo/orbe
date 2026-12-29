import AppKit
import OrbeEditorCore

extension MetalTextView: @preconcurrency NSTextInputClient {
  private var site: EditingSite? { surface?.primarySite }

  func insertText(_ string: Any, replacementRange: NSRange) {
    guard let surface, let site else { return }
    let plain = (string as? NSAttributedString)?.string ?? string as? String ?? ""
    surface.inputScope {
      site.editor.insertText(site.lineBreak.normalize(plain), replacement: replacementRange)
    }
  }

  func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    guard let surface, let site else { return }
    let attributed =
      string as? NSAttributedString ?? NSAttributedString(string: string as? String ?? "")
    let (marked, selected) = Self.normalize(
      attributed, selected: selectedRange, to: site.lineBreak)
    surface.inputScope {
      site.editor.setMarkedText(
        marked.string, selected: selected, replacement: replacementRange,
        appearance: Self.appearance(
          of: marked, selected: selected, appearance: effectiveAppearance, space: surface.space))
    }
  }

  func unmarkText() {
    guard let site else { return }
    surface?.inputScope { site.editor.unmarkText() }
  }

  func selectedRange() -> NSRange {
    guard let editor = site?.editor else { return NSRange(location: NSNotFound, length: 0) }
    return editor.composition?.selection ?? editor.state.cursors.primary.selection
  }

  func markedRange() -> NSRange {
    site?.editor.composition?.range ?? NSRange(location: NSNotFound, length: 0)
  }

  func hasMarkedText() -> Bool {
    site?.editor.isComposing ?? false
  }

  func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?)
    -> NSAttributedString?
  {
    guard let site, let text = site.editingEnvironment()?.text, range.location != NSNotFound,
      range.location < text.length
    else { return nil }
    let clipped = NSRange(
      location: range.location, length: min(NSMaxRange(range), text.length) - range.location)
    guard clipped.length > 0 else { return nil }
    actualRange?.pointee = clipped
    return NSAttributedString(string: text.substring(clipped), attributes: [.font: site.font])
  }

  func validAttributesForMarkedText() -> [NSAttributedString.Key] {
    [
      .underlineStyle, .underlineColor, .markedClauseSegment, .backgroundColor,
      NSAttributedString.Key("NSTextInputReplacementRangeAttributeName"),
    ]
  }

  func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
    guard let site, let env = site.editingEnvironment(), let window else { return .zero }
    let text = env.text
    let location = min(
      max(0, range.location == NSNotFound ? text.length : range.location), text.length)
    let row = text.row(containing: location)
    let end = min(
      max(location, location + max(0, range.length)), NSMaxRange(text.contentRange(ofRow: row)))
    let marked = site.markedLine
    let clipped = site.segmentRange(
      NSRange(location: location, length: max(0, end - location)), row: row, env)
    actualRange?.pointee = clipped
    let upstream =
      clipped.length == 0 && site.editor.state.cursors.primary.upstream(at: clipped.location)
    return window.convertToScreen(
      convert(
        site.surface.viewRect(
          site.textRect(clipped, row: row, env, marked: marked, upstream: upstream)), to: nil))
  }

  func characterIndex(for point: NSPoint) -> Int {
    guard let window else { return NSNotFound }
    let viewPoint = convert(window.convertPoint(fromScreen: point), from: nil)
    guard bounds.contains(viewPoint), let site = primarySite(at: viewPoint) else {
      return NSNotFound
    }
    let local = site.surface.local(viewPoint)
    if let marked = site.markedCharacter(at: local) { return marked }
    return site.character(at: local)?.location ?? NSNotFound
  }

  private func primarySite(at point: CGPoint) -> EditingSite? {
    guard let surface, place?.surface(at: point) === surface, let primary = surface.primarySite
    else { return nil }
    let site: EditingSite? =
      switch surface.target(at: surface.local(point)) {
      case .body: surface.bodySite
      case .field(let site): site
      case .button, .zoneText, .zoneSpace, .leadingMark, .foldBand, .rowBand, .gutterButton,
        .gutterSpace, .numberSelect:
        nil
      }
    return site === primary ? site : nil
  }

  func baselineDeltaForCharacter(at anIndex: Int) -> CGFloat {
    guard let site else { return 0 }
    return site.lineHeight - site.baseline
  }

  func windowLevel() -> Int {
    window?.level.rawValue ?? 0
  }

  func drawsVerticallyForCharacter(at charIndex: Int) -> Bool { false }

  func fractionOfDistanceThroughGlyph(for point: NSPoint) -> CGFloat {
    guard let window else { return 0 }
    let viewPoint = convert(window.convertPoint(fromScreen: point), from: nil)
    guard let site = primarySite(at: viewPoint), let env = site.editingEnvironment() else {
      return 0
    }
    let local = site.surface.local(viewPoint)
    guard let cluster = site.character(at: local) else { return 0 }
    let text = env.text
    let row = text.row(containing: cluster.location)
    let start = text.lineStart(row)
    let x = site.lineX(of: local)
    let ends = [(cluster.location, false), (NSMaxRange(cluster), true)].map {
      env.geometry.place(ofColumn: $0.0 - start, row: row, upstream: $0.1).x
    }
    let (x0, x1) = (ends.min() ?? 0, ends.max() ?? 0)
    return x1 > x0 ? min(max((x - x0) / (x1 - x0), 0), 1) : 0
  }

  var unionRectInVisibleSelectedRange: NSRect {
    guard let site, let env = site.editingEnvironment(), let window else { return .zero }
    let selection = selectedRange()
    let text = env.text
    let rows = text.rows(of: selection)
    let visible = site.visibleRows
    let first = min(max(rows.lowerBound, visible.lowerBound), rows.upperBound)
    let last = max(min(rows.upperBound, visible.upperBound), first)
    let marked = site.markedLine
    let upstream =
      selection.length == 0 && site.editor.state.cursors.primary.upstream(at: selection.location)
    var union = NSRect.null
    for row in first...last {
      let content = text.contentRange(ofRow: row)
      let start = max(selection.location, text.lineStart(row))
      let end = min(NSMaxRange(selection), NSMaxRange(content))
      for rect in site.textRects(
        NSRange(location: start, length: max(0, end - start)), row: row, env, marked: marked,
        upstream: upstream)
      {
        union = union.union(rect)
      }
    }
    let shown = union.intersection(site.textArea)
    return window.convertToScreen(
      convert(site.surface.viewRect(shown.isNull ? union : shown), to: nil))
  }

  var documentVisibleRect: NSRect {
    guard let window, let site else { return .zero }
    return window.convertToScreen(convert(site.surface.viewRect(site.textArea), to: nil))
  }

  private static func normalize(
    _ string: NSAttributedString, selected: NSRange, to lineBreak: LineBreak
  ) -> (NSAttributedString, NSRange) {
    let units = Array(string.string.utf16)
    guard units.contains(where: { $0 == 0x0A || $0 == 0x0D }) else { return (string, selected) }
    let result = NSMutableAttributedString(attributedString: string)
    var location = selected.location
    var end = NSMaxRange(selected)
    var index = units.count - 1
    while index >= 0 {
      defer { index -= 1 }
      guard units[index] == 0x0A || units[index] == 0x0D else { continue }
      let pair = units[index] == 0x0A && index > 0 && units[index - 1] == 0x0D
      let range = NSRange(location: pair ? index - 1 : index, length: pair ? 2 : 1)
      if pair { index -= 1 }
      guard result.attributedSubstring(from: range).string != lineBreak.string else { continue }
      let delta = lineBreak.string.utf16.count - range.length
      result.replaceCharacters(in: range, with: lineBreak.string)
      if range.location < location { location += delta }
      if range.location < end { end += delta }
    }
    return (result, NSRange(location: location, length: max(0, end - location)))
  }

  static func appearance(
    of string: NSAttributedString, selected: NSRange, appearance: NSAppearance, space: CGColorSpace
  ) -> MarkedAppearance {
    let resolve = { (color: NSColor) in
      FrameColor(color, appearance: appearance, space: space).packed
    }
    var clauses: [MarkedClause] = []
    let whole = NSRange(location: 0, length: string.length)
    string.enumerateAttributes(in: whole) { attributes, range, _ in
      let style = (attributes[.underlineStyle] as? NSNumber)?.intValue
      guard
        style != nil || attributes[.markedClauseSegment] != nil
          || attributes[.backgroundColor] != nil
      else { return }
      let underline = (attributes[.underlineColor] as? NSColor).flatMap {
        $0.alphaComponent > 0 ? resolve($0) : nil
      }
      let clause = MarkedClause(
        range: range, active: (style ?? 0) & 0xFF >= NSUnderlineStyle.thick.rawValue,
        underline: underline,
        background: (attributes[.backgroundColor] as? NSColor).map(resolve))
      if let last = clauses.last, NSMaxRange(last.range) == range.location,
        last.active == clause.active,
        last.underline == clause.underline, last.background == clause.background,
        attributes[.markedClauseSegment] == nil
      {
        clauses[clauses.count - 1].range.length += range.length
      } else {
        clauses.append(clause)
      }
    }
    guard clauses.isEmpty else { return MarkedAppearance(clauses: clauses, filled: false) }
    let active =
      selected.length > 0
      ? [MarkedClause(range: selected, active: true, underline: nil, background: nil)] : []
    return MarkedAppearance(clauses: active, filled: true)
  }
}

// swiftlint:disable unused_setter_value
extension MetalTextView: @preconcurrency NSTextInputTraits {
  var autocorrectionType: NSTextInputTraitType {
    get { .no }
    set {}
  }
  var spellCheckingType: NSTextInputTraitType {
    get { .no }
    set {}
  }
  var grammarCheckingType: NSTextInputTraitType {
    get { .no }
    set {}
  }
  var smartQuotesType: NSTextInputTraitType {
    get { .no }
    set {}
  }
  var smartDashesType: NSTextInputTraitType {
    get { .no }
    set {}
  }
  var smartInsertDeleteType: NSTextInputTraitType {
    get { .no }
    set {}
  }
  var textReplacementType: NSTextInputTraitType {
    get { .no }
    set {}
  }
  var dataDetectionType: NSTextInputTraitType {
    get { .no }
    set {}
  }
  var linkDetectionType: NSTextInputTraitType {
    get { .no }
    set {}
  }
  var textCompletionType: NSTextInputTraitType {
    get { .no }
    set {}
  }
  var inlinePredictionType: NSTextInputTraitType {
    get { .no }
    set {}
  }
  var mathExpressionCompletionType: NSTextInputTraitType {
    get { .no }
    set {}
  }
  var writingToolsBehavior: NSWritingToolsBehavior {
    get { .none }
    set {}
  }
}
// swiftlint:enable unused_setter_value
