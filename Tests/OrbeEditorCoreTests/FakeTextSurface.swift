import AppKit
import OrbeEditorCore

@MainActor
final class FakeTextSurface: TextSurface {
  let view = NSView()
  var responder: NSView { view }
  private(set) var storage: NSMutableString
  weak var delegate: TextSurfaceDelegate?
  private(set) var undoBoundaries = 0
  private(set) var lineMarks = LineMarks.empty
  private(set) var lineMarkPushes = 0
  weak var host: TextSurfaceHost?
  var viewport = TextViewport.empty
  var selectedRange = NSRange(location: 0, length: 0) {
    didSet { delegate?.surfaceDidChangeSelection(self) }
  }
  var caretLocation: Int { NSMaxRange(selectedRange) }
  var cursorSelections: [NSRange] { [selectedRange] }
  func selectAllOccurrences() {}
  var searchContinuation: SearchQuestion? { nil }
  private(set) var indentation = Indentation.fallback
  private(set) var lineBreak = LineBreak.lf

  init(text: String) {
    storage = NSMutableString(string: text)
  }

  func show(row: Int) {
    viewport = TextViewport(
      top: RowPosition(line: row), visibleLines: 10, lines: [row...(row + 10)])
    delegate?.surfaceDidChangeViewport(self)
  }

  var text: String { storage as String }
  var length: Int { storage.length }
  func substring(in range: NSRange) -> String { storage.substring(with: range) }
  private(set) var changedRoles: [IndexSet] = []

  var highlights: [HighlightSpan] {
    (delegate as? EditorDocument)?.waitUntilCaughtUp()
    return delegate?.surfaceContent(self).roles.roles(in: NSRange(location: 0, length: length))
      ?? []
  }

  private(set) var pulled: [(content: SurfaceContent, surfaceText: String)] = []

  private func pull() {
    guard let delegate else { return }
    pulled.append((delegate.surfaceContent(self), text))
  }

  func rolesDidChange(_ ranges: IndexSet) {
    changedRoles.append(ranges)
    pull()
  }

  func markUndoBoundary() { undoBoundaries += 1 }

  func setLineMarks(_ marks: LineMarks) {
    lineMarks = marks
    lineMarkPushes += 1
    pull()
  }

  func reveal(_ range: NSRange, policy: TextReveal) {}

  func scroll(to position: RowPosition) {}

  var readingPosition: ReadingPosition {
    let position = viewport.top
    let text = TextRope(storage as String)
    guard position.line < text.lineCount else {
      return ReadingPosition(offset: text.length + 1, rows: position.offset)
    }
    return ReadingPosition(offset: text.lineStart(position.line), rows: position.offset)
  }

  func scroll(to reading: ReadingPosition) {}

  func lineRow(of position: RowPosition) -> LineRow {
    position.offset < 0
      ? LineRow(line: position.line, offset: position.offset)
      : LineRow(line: position.line, segment: position.offset)
  }

  func position(ofLineRow row: LineRow) -> RowPosition {
    RowPosition(line: row.line, offset: row.offset < 0 ? row.offset : row.segment)
  }

  func reveal(from: RowPosition, to: RowPosition, policy: TextReveal, motion: ScrollMotion) {}

  func reveal(
    _ zone: SurfaceZone, from top: CGFloat, to bottom: CGFloat, policy: TextReveal,
    motion: ScrollMotion
  ) {}

  func rowSourceRolesDidChange(_ ranges: IndexSet) {}

  func redrawZone(_ zone: SurfaceZone) {}

  func replaceText(of field: ZoneTextField, with text: String) {}

  func focus(_ field: ZoneTextField) {}

  func setPresentation(_ presentation: SurfacePresentation, rows: SurfaceRows) {}

  func setCharacters(_ characters: SurfaceCharacters) {}

  func setInsertedCharacters(_ characters: InsertedCharacters) {}

  var isEditable = true

  func close() {}

  func setHighlights(_ ranges: [NSRange], for kind: TextHighlightKind) {}

  func setIndentation(_ indentation: Indentation) { self.indentation = indentation }

  func setLineBreak(_ lineBreak: LineBreak) { self.lineBreak = lineBreak }

  func commitMarkedText() {}

  func replaceAll(with text: String) {
    let caret = selectedRange.location
    replace(NSRange(location: 0, length: length), with: text)
    selectedRange = NSRange(location: min(caret, length), length: 0)
  }

  func replace(_ range: NSRange, with replacement: String) {
    storage.replaceCharacters(in: range, with: replacement)
    delegate?.surface(self, didChange: [TextEdit(range: range, replacement: replacement)])
  }

  func apply(_ edits: [TextEdit]) {
    for edit in edits.reversed() {
      storage.replaceCharacters(
        in: edit.range, with: String(decoding: edit.replacement, as: UTF16.self))
    }
    delegate?.surface(self, didChange: edits)
  }

  func focus(_ focused: Bool) {
    delegate?.surface(self, focusDidChange: focused)
  }

  func texts(of role: SyntaxRole) -> Set<String> {
    Set(highlights.filter { $0.role == role }.map { substring(in: $0.range) })
  }
}

enum Queries {
  static let root = Bundle(for: FakeTextSurface.self).bundleURL.deletingLastPathComponent()
  static let samples = Bundle.module.resourceURL!.appendingPathComponent("Fixtures/samples")
}
