import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

extension FramePerfTests {
  static let sideSize = CGSize(width: 568, height: 700)

  func testTypingInASideBySideLongParagraphDiff() throws {
    let lines = Self.paragraphs(length: 5_000, bytes: 400_000).components(separatedBy: "\n")
    let diff = Self.periodicDiff(
      lines, period: 20, change: Self.changingMiddle,
      added: { [Self.changingMiddle(lines[($0 * 20 + 8) % lines.count]), ""] })
    let (_, right) = try attachSide(diff)
    let changed = diff.lines.hunks.filter { $0.oldLines.count == 1 && $0.newLines.count == 1 }
    let row = changed[changed.count / 2].newLines.lowerBound
    let text = right.document.text
    _ = gateStrokes(
      right, scenario: "typing", label: "long-paragraphs diff side added line",
      caret: text.lineStart(row) + text.contentRange(ofRow: row).length / 2, stroke: Self.type)
  }

  func testTypingInASideBySideDiffWithManyWrappedLines() throws {
    let paragraphs = Self.paragraphs(length: 150, bytes: 1_000_000).components(separatedBy: "\n")
    let japanese = Self.periodicDiff(
      paragraphs, period: 20, change: Self.changingMiddle,
      added: { [Self.changingMiddle(paragraphs[($0 * 20 + 8) % paragraphs.count]), ""] })
    let ascii = Self.asciiLines(count: 10_400, length: 96)
    let twoSegments = Self.periodicDiff(
      ascii, period: 20, change: { $0 + " changed" },
      added: {
        [ascii[($0 * 20 + 9) % ascii.count] + " added", ascii[($0 * 20 + 10) % ascii.count]]
      })
    for (label, diff, uniform) in [
      ("1MB japanese diff side context line", japanese, false),
      ("1MB two-segment diff side context line", twoSegments, true),
    ] {
      let (left, right) = try attachSide(diff)
      if uniform {
        for opened in [left, right] {
          let text = opened.document.text
          let counts = Self.segments(of: text, rows: 0..<text.lineCount - 1, on: opened.surface)
          XCTAssertEqual(Set(counts), [2], "\(label): 前提: 片側の幅でどの行も 2 段")
        }
      }
      let text = right.document.text
      let lines = diff.lines
      let row = Self.contextRow(lines.hunks, in: text, from: text.lineCount / 2)
      _ = gateStrokes(
        right, scenario: "typing", label: label, caret: text.lineStart(row) + 4,
        stroke: lineBreaks(left: left, right: right) { Self.breaking(lines, row: row, by: $0) })
    }
  }

  func testTypingInASideBySideDiffAlternatingPairsAndPads() throws {
    let diff = Self.alternatingDiff()
    let (left, right) = try attachSide(diff)
    let hunk = try XCTUnwrap(diff.lines.hunks.first)
    let row = hunk.newLines.count / 2 / 3 * 3 + 1
    _ = gateStrokes(
      right, scenario: "typing", label: "alternating pairs and pads diff side added line",
      caret: right.document.text.lineStart(row) + 4,
      stroke: lineBreaks(left: left, right: right) { count in
        LineCorrespondence(
          hunks: [LineHunk(old: hunk.oldLines, new: 0..<hunk.newLines.count + count)],
          pairs: diff.lines.pairs.map {
            $0.new > row ? LinePair(old: $0.old, new: $0.new + count) : $0
          })
      })
  }

  func testTypingAtTheHeadOfASideBySideNewFileDiff() throws {
    let text = Self.paragraphs(length: 500, bytes: 2_300_000)
    XCTAssertLessThan(text.utf8.count, Self.wrapLimit, "前提: 上限より小さい")
    let lines = TextRope(text).lineCount
    let (left, right) = try attachSide(
      SideDiff(
        old: nil, new: text,
        lines: LineCorrespondence(hunks: [LineHunk(old: 0..<0, new: 0..<lines)])))
    _ = gateStrokes(
      right, scenario: "typing", label: "near-limit new file diff side head", caret: 0,
      stroke: lineBreaks(left: left, right: right, absentOld: true) {
        LineCorrespondence(hunks: [LineHunk(old: 0..<0, new: 0..<lines + $0)])
      })
  }

  func lineBreaks(
    left: Opened, right: Opened, absentOld: Bool = false, lines: (Int) -> LineCorrespondence
  ) -> @MainActor (MetalTextSurface, Int) -> Void {
    let old = absentOld ? 0 : left.document.text.lineCount
    let new = right.document.text.lineCount
    let placed = (1...120).map { Self.sideRows(lines($0), old: old, new: new + $0) }
    var typed = 0
    return { surface, _ in
      surface.editor.perform(.insert("\n"))
      left.surface.setRows(placed[typed].left)
      surface.setRows(placed[typed].right)
      typed += 1
    }
  }

  static func breaking(_ lines: LineCorrespondence, row: Int, by count: Int) -> LineCorrespondence {
    let hunks = lines.hunks
    let above = hunks.filter { $0.newLines.upperBound <= row }
    let old = row - above.reduce(0) { $0 + $1.newLines.count - $1.oldLines.count }
    let below = hunks.dropFirst(above.count).map { hunk in
      LineHunk(
        old: hunk.oldLines,
        new: (hunk.newLines.lowerBound + count)..<(hunk.newLines.upperBound + count))
    }
    return LineCorrespondence(
      hunks: above + [LineHunk(old: old..<old + 1, new: row..<row + 1 + count)] + below,
      pairs: lines.pairs.filter { $0.new < row } + [LinePair(old: old, new: row + count)]
        + lines.pairs.filter { $0.new > row }.map { LinePair(old: $0.old, new: $0.new + count) })
  }

  struct SideDiff {
    var old: String?
    var new: String?
    var lines: LineCorrespondence
  }

  static func sidePresentation(absent: Bool = false) -> SurfacePresentation {
    var presentation = diffPresentation(columns: 1)
    presentation.numbersOwnLines = !absent
    return presentation
  }

  static func sideRows(_ lines: LineCorrespondence, old: Int, new: Int) -> (
    left: SurfaceRows, right: SurfaceRows
  ) {
    var left = SideRowsBuilder(limit: old, style: 1)
    var right = SideRowsBuilder(limit: new, style: 0)
    for blocks in lines.changes {
      for block in blocks.map(\.lines) {
        left.add(block.oldLines, pads: block.newLines.count - block.oldLines.count)
        right.add(block.newLines, pads: block.oldLines.count - block.newLines.count)
      }
      left.end(at: blocks.hunk.oldLines.upperBound)
      right.end(at: blocks.hunk.newLines.upperBound)
    }
    return (left.rows, right.rows)
  }

  func attachSide(_ diff: SideDiff, size: CGSize = sideSize) throws -> (
    left: Opened, right: Opened
  ) {
    let left = try open(diff.old ?? "", size: size, placed: false)
    let right = try open(diff.new ?? "", size: size, placed: false)
    let rows = Self.sideRows(
      diff.lines, old: diff.old == nil ? 0 : left.document.text.lineCount,
      new: diff.new == nil ? 0 : right.document.text.lineCount)
    left.surface.setPresentation(Self.sidePresentation(absent: diff.old == nil), rows: rows.left)
    right.surface.setPresentation(Self.sidePresentation(absent: diff.new == nil), rows: rows.right)
    left.surface.isEditable = false
    stackSide(left, right, size: size)
    return (left, right)
  }

  func stackSide(_ left: Opened, _ right: Opened, size: CGSize, pointer: CGPoint? = nil) {
    left.surface.leaveDocumentStack()
    right.surface.leaveDocumentStack()
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    stack.view.appearance = NSAppearance(named: .darkAqua)
    let whole = CGSize(width: size.width * 2 + 1, height: size.height)
    if let pointer {
      let window = PointerWindow(
        contentRect: NSRect(origin: .zero, size: whole), styleMask: [.borderless],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.answersAsKey = true
      window.contentView = stack.place.view
      window.pointer = stack.place.view.convert(pointer, to: nil)
      pointerWindows.append(window)
    }
    stack.viewStateDidChange(
      size: whole, scale: 2, space: FrameMaterial.defaultSpace, visible: true)
    stack.setSections(
      [StackSection(id: "pair", body: .pair(left: left.surface, right: right.surface))],
      layout: StackLayout(leftWidth: size.width))
    stack.keySurface = right.surface
    driver.bind(stack.place.id)
    let id = stack.place.id
    RenderThread.shared.performAndWait { $0.place(id)?.recorder.keepsTotals = true }
    sideStacks.append(stack)
    waitUntilIdle(right.surface)
  }

  static func periodicDiff(
    _ lines: [String], period: Int, bytes: Int = .max, overshoot: Bool = false,
    change: (String) -> String, added: (Int) -> [String]
  ) -> SideDiff {
    var old: [String] = []
    var new: [String] = []
    var hunks: [LineHunk] = []
    var pairs: [LinePair] = []
    var total = 0
    for (k, start) in stride(from: 0, through: lines.count - period, by: period).enumerated() {
      let unit = Array(lines[start..<start + period])
      let more = added(k)
      let next = [change(unit[0]), unit[1]] + unit[4..<6] + more + unit[6...]
      guard total <= bytes else { break }
      let size = (unit + next).reduce(0) { $0 + $1.utf8.count + 1 }
      guard overshoot || total + size <= bytes else { break }
      total += size
      let (o, n) = (old.count, new.count)
      hunks += [
        LineHunk(old: o..<o + 1, new: n..<n + 1),
        LineHunk(old: o + 2..<o + 4, new: n + 2..<n + 2),
        LineHunk(old: o + 6..<o + 6, new: n + 4..<n + 4 + more.count),
      ]
      pairs.append(LinePair(old: o, new: n))
      old += unit
      new += next
    }
    return SideDiff(
      old: old.joined(separator: "\n") + "\n", new: new.joined(separator: "\n") + "\n",
      lines: LineCorrespondence(hunks: hunks, pairs: pairs))
  }

  static func alternatingDiff() -> SideDiff {
    let old = asciiLines(count: 4_800, length: 45)
    var new: [String] = []
    var pairs: [LinePair] = []
    for start in stride(from: 0, to: old.count, by: 3) {
      pairs += [LinePair(old: start, new: start), LinePair(old: start + 1, new: start + 2)]
      new += [old[start] + " // changed", "let added\(start) = 0", old[start + 1] + " // changed"]
    }
    return SideDiff(
      old: old.joined(separator: "\n"), new: new.joined(separator: "\n"),
      lines: LineCorrespondence(
        hunks: [LineHunk(old: 0..<old.count, new: 0..<new.count)], pairs: pairs))
  }

  static func changingMiddle(_ line: String) -> String {
    let middle = line.index(line.startIndex, offsetBy: line.count / 2)
    return line[..<middle] + "（変えた所）" + line[middle...]
  }

  static func asciiLines(count: Int, length: Int) -> [String] {
    (0..<count).map { row in
      var line = "let row\(row) = compute(offset: \(row))"
      var k = row
      while line.count < length {
        line += " + value\(k % 97)"
        k += 1
      }
      return String(line.prefix(length))
    }
  }

  static func contextRow(_ hunks: [LineHunk], in text: TextRope, from: Int) -> Int {
    var row = from
    while hunks.contains(where: { ($0.newLines.lowerBound - 1)...$0.newLines.upperBound ~= row })
      || text.contentRange(ofRow: row).length < 5
    {
      row += 1
    }
    return row
  }

  static func segments(of text: TextRope, rows: Range<Int>, on surface: MetalTextSurface) -> [Int] {
    guard let width = surface.wrapWidth(lineCount: text.lineCount) else { return [] }
    let metrics = surface.wrapMetrics(width: width, tabWidth: surface.wrapTabWidth)
    return LineWrap.wrap(rows: rows, in: text, metrics).map { $0?.segments ?? 1 }
  }
}

private struct SideRowsBuilder {
  let limit: Int
  let style: Int
  private var spans: [LineSpan] = []
  private var insertions: [RowInsertion] = []

  init(limit: Int, style: Int) {
    self.limit = limit
    self.style = style
  }

  var rows: SurfaceRows { SurfaceRows(insertions: insertions, spans: spans) }

  mutating func add(_ lines: Range<Int>, pads: Int) {
    if !lines.isEmpty { span(lines.lowerBound, style: style) }
    if pads > 0 {
      insertions.append(
        RowInsertion(
          line: lines.upperBound,
          content: .lines(Array(repeating: InsertedLine(style: 2), count: pads))))
    }
  }

  mutating func end(at line: Int) { span(line, style: nil) }

  private mutating func span(_ line: Int, style: Int?) {
    guard line < limit else { return }
    if spans.last?.line == line { spans.removeLast() }
    if let last = spans.last, last.style == style { return }
    spans.append(LineSpan(line: line, style: style))
  }
}
