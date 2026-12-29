import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension FramePerfTests {
  func testDiffInlineOverTheLimit() throws {
    try measureDiffInline(bytes: Self.overLimitBytes)
  }

  func testWrappedDiffInline() throws {
    try measureDiffInline(bytes: 1_000_000)
  }

  static let overLimitBytes = 3_000_000

  func measureDiffInline(bytes: Int) throws {
    let old = try open(Self.swiftSource(bytes: bytes).replacingOccurrences(of: "Item", with: "Old"))
    let source = DocumentRowSource(old.document)
    _ = try measure(
      label: bytes > Self.wrapLimit ? "3MB diff inline over the limit" : "1MB wrapped diff inline",
      text: Self.swiftSource(bytes: bytes)
    ) { opened in
      let lineCount = opened.document.text.lineCount
      opened.surface.setPresentation(
        Self.diffPresentation(columns: 2),
        rows: Self.inlineRows(lineCount: lineCount, source: source))
      opened.surface.isEditable = false
      XCTAssertEqual(opened.surface.rows.wrapping == nil, bytes > Self.wrapLimit, "前提: 上限と折り返し")
    }
  }

  func testWrappedLongParagraphDiff() throws {
    let old = try open(
      Self.paragraphs(length: 2_000, bytes: 200_000).replacingOccurrences(
        of: "段", with: "行"))
    let source = DocumentRowSource(old.document)
    _ = try measure(
      label: "wrapped-paragraphs diff inline", text: Self.paragraphs(length: 2_000, bytes: 200_000)
    ) { opened in
      let lineCount = opened.document.text.lineCount
      opened.surface.setPresentation(
        Self.diffPresentation(columns: 2),
        rows: Self.paragraphRows(lineCount: lineCount, source: source))
      opened.surface.isEditable = false
    }
  }

  func testWrappedDeletedFileDiff() throws {
    let old = try open(Self.swiftSource(bytes: 1_000_000))
    let source = DocumentRowSource(old.document)
    _ = try measure(label: "1MB deleted file diff inline", text: "") { opened in
      opened.surface.setPresentation(
        Self.diffPresentation(columns: 2), rows: Self.deletedFileRows(source: source))
      opened.surface.isEditable = false
    }
  }

  func testDiffSideBySide() throws {
    let text = Self.swiftSource(bytes: 1_000_000)
    let left = try open(text.replacingOccurrences(of: "Item", with: "Old"), waitForColors: true)
    let right = try open(text, waitForColors: true)
    for (index, opened) in [left, right].enumerated() {
      opened.surface.setPresentation(
        Self.diffPresentation(columns: 1),
        rows:
          Self.paddedRows(lineCount: opened.document.text.lineCount, odd: index == 1))
      opened.surface.isEditable = false
    }
    stackSide(left, right, size: CGSize(width: 800, height: 600))
    scrollSideBySide("1MB diff side", left: left, right: right)
  }

  func testTypingInDiff() throws {
    let huge = Self.swiftSource(bytes: Self.overLimitBytes)
    let hugeOld = try open(huge.replacingOccurrences(of: "Item", with: "Old"))
    let inline = try attach(huge)
    inline.surface.setPresentation(
      Self.diffPresentation(columns: 2),
      rows:
        Self.inlineRows(
          lineCount: inline.document.text.lineCount, source: DocumentRowSource(hugeOld.document)))
    XCTAssertNil(inline.surface.rows.wrapping, "前提: 上限を超える diff は折り返さない")
    _ = gateStrokes(
      inline, scenario: "typing", label: "3MB diff inline over the limit", stroke: Self.type)

    let text = Self.swiftSource(bytes: 1_000_000)
    let old = try open(text.replacingOccurrences(of: "Item", with: "Old"), waitForColors: true)
    let right = try open(text, waitForColors: true)
    for (index, opened) in [old, right].enumerated() {
      opened.surface.setPresentation(
        Self.diffPresentation(columns: 1),
        rows:
          Self.paddedRows(lineCount: opened.document.text.lineCount, odd: index == 1))
    }
    old.surface.isEditable = false
    stackSide(old, right, size: CGSize(width: 800, height: 600))
    _ = gateStrokes(right, scenario: "typing", label: "1MB diff side right", stroke: Self.type)
  }

  func testTypingInAWrappedInlineDiff() throws {
    let text = Self.swiftSource(bytes: 1_000_000)
    let old = try open(text.replacingOccurrences(of: "Item", with: "Old"))
    let swift = try attach(text)
    swift.surface.setPresentation(
      Self.diffPresentation(columns: 2),
      rows:
        Self.inlineRows(
          lineCount: swift.document.text.lineCount, source: DocumentRowSource(old.document)))
    _ = gateStrokes(swift, scenario: "typing", label: "1MB wrapped diff inline", stroke: Self.type)

    let paragraphs = Self.paragraphs(length: 5_000, bytes: 200_000)
    let oldParagraphs = try open(paragraphs.replacingOccurrences(of: "段", with: "行"))
    let markdown = try attach(paragraphs)
    let lineCount = markdown.document.text.lineCount
    markdown.surface.setPresentation(
      Self.diffPresentation(columns: 2),
      rows:
        Self.paragraphRows(lineCount: lineCount, source: DocumentRowSource(oldParagraphs.document)))
    let period = lineCount / 2 / 16 * 16
    let added = period + 14
    XCTAssertEqual(markdown.surface.rows.style(ofLine: added), 0, "前提: 追加の行")
    XCTAssertNil(markdown.surface.rows.style(ofLine: period), "前提: 文脈の行")
    let body = markdown.document.text
    _ = gateStrokes(
      markdown, scenario: "typing", label: "wrapped-paragraphs diff added line",
      caret: body.lineStart(added) + body.contentRange(ofRow: added).length / 2,
      stroke: Self.type)
    _ = gateStrokes(
      markdown, scenario: "typing", label: "wrapped-paragraphs diff context line",
      caret: markdown.document.text.lineStart(period) + 4, stroke: Self.typeWithEnter)
  }

  static func typeWithEnter(_ surface: MetalTextSurface, _ k: Int) {
    if k % 10 == 9 {
      surface.editor.perform(.insert("\n"))
    } else {
      type(surface, k)
    }
  }

  static func diffPresentation(columns: Int) -> SurfacePresentation {
    SurfacePresentation(
      showsMinimap: false, numberColumns: columns, numberWidth: 44, numberTrailing: 6,
      signWidth: columns == 2 ? 18 : 0, showsMarks: false, lineStyles: diffLineStyles,
      gapStyle: columns == 1 ? 2 : nil)
  }

  static let diffLineStyles = [
    LineStyle(
      background: .color(NSColor(srgbRed: 0.2, green: 0.4, blue: 0.9, alpha: 0.12)), sign: "+",
      signColor: .systemBlue),
    LineStyle(
      background: .color(NSColor(srgbRed: 0.9, green: 0.5, blue: 0.2, alpha: 0.12)), sign: "−",
      signColor: .systemOrange),
    LineStyle(background: .hatch(color: NSColor(white: 0.55, alpha: 0.3), width: 1, spacing: 6)),
  ]

  static func inlineRows(lineCount: Int, source: DocumentRowSource) -> SurfaceRows {
    var insertions: [RowInsertion] = []
    var spans: [LineSpan] = []
    var old = 0
    let last = source.rowSourceContent.text.lineCount - 1
    for start in stride(from: 0, to: lineCount - 8, by: 8) {
      spans.append(LineSpan(line: start, otherNumber: old + 1))
      old += 6
      let removed = (0..<3).map { InsertedLine(line: min(old + $0, last), style: 1) }
      insertions.append(RowInsertion(line: start + 6, content: .lines(removed)))
      old += 3
      spans.append(LineSpan(line: start + 6, style: 0))
    }
    return SurfaceRows(insertions: insertions, spans: spans, sources: [source])
  }

  static func paragraphRows(lineCount: Int, source: DocumentRowSource) -> SurfaceRows {
    var insertions: [RowInsertion] = []
    var spans: [LineSpan] = []
    var old = 0
    let last = source.rowSourceContent.text.lineCount - 1
    for start in stride(from: 0, to: lineCount - 16, by: 16) {
      spans.append(LineSpan(line: start, otherNumber: old + 1))
      old += 12
      let removed = (0..<3).map { InsertedLine(line: min(old + $0, last), style: 1) }
      insertions.append(RowInsertion(line: start + 12, content: .lines(removed)))
      old += 4
      spans.append(LineSpan(line: start + 12, style: 0))
    }
    return SurfaceRows(insertions: insertions, spans: spans, sources: [source])
  }

  static func deletedFileRows(source: DocumentRowSource) -> SurfaceRows {
    let count = source.rowSourceContent.text.lineCount
    return SurfaceRows(
      insertions: [
        RowInsertion(
          line: 0, content: .lines((0..<count).map { InsertedLine(line: $0, style: 1) }))
      ], sources: [source])
  }

  static func paddedRows(lineCount: Int, odd: Bool) -> SurfaceRows {
    let pads = (0..<3).map { _ in InsertedLine(style: 2) }
    return SurfaceRows(
      insertions: stride(from: odd ? 6 : 12, to: lineCount, by: 12).map {
        RowInsertion(line: $0, content: .lines(pads))
      })
  }
}

@MainActor
final class DocumentRowSource: SurfaceRowSource {
  let document: EditorDocument

  init(_ document: EditorDocument) {
    self.document = document
  }

  var rowSourceContent: SurfaceContent {
    SurfaceContent(text: document.text, roles: document.roles, version: document.version)
  }
}
