import AppKit
import OrbeEditorCore

extension MetalTextSurface {
  var insertedBytesTotal: Int { inserted.reduce(0) { $0 + $1.bytes } }

  func wraps(_ text: TextRope) -> Bool {
    let limit = min(style.wrapLimit, partner?.style.wrapLimit ?? .max)
    return text.utf8Length + insertedBytesTotal + (partner?.wrapBytes ?? 0) <= limit
  }

  var wrappingIsStale: Bool {
    guard let text = currentContent?.text else { return false }
    let wrapped = rows.wrapping != nil
    guard wraps(text) != wrapped else { return false }
    return wrapped || wrapWidth(lineCount: text.lineCount) != nil
  }

  func wrapWidth(lineCount: Int) -> Double? {
    let text = config.layout(size: size, lineCount: lineCount, rows: rows, arrangement: arrangement)
      .text
    guard text.width > 0, text.height > 0 else { return nil }
    return Double(text.width - config.cell)
  }

  var wrapTabWidth: Double { Double(config.tabWidth(columns: indentation.unit)) }

  func wrapMetrics(width: Double, tabWidth: Double) -> LineWrap.Metrics {
    let config = config
    return LineWrap.Metrics(
      font: config.font, width: CGFloat(width), tabWidth: CGFloat(tabWidth), ascii: asciiWidths
    ) { omitted in
      let units = ContiguousArray(config.omittedLabel(omitted).utf16)
      let glyphs = GlyphFonts.glyphs(units, font: config.font)
      return config.cell + units.indices.reduce(0) { $0 + (glyphs.width(at: $1) ?? 0) }
    }
  }

  func settleWraps(_ content: SurfaceContent?) -> RowLayout? {
    guard let content else { return nil }
    let text = content.text
    let tabWidth = wrapTabWidth
    guard wraps(text), let width = wrapWidth(lineCount: text.lineCount) else {
      guard rows.wrapping != nil else { return nil }
      let before = rows
      rows.setWrapping(nil)
      return before
    }
    if let current = rows.wrapping, current.width == width, current.tabWidth == tabWidth,
      current.lines.lineCount == text.lineCount, current.version == content.version
    {
      return nil
    }
    let before = rows
    let metrics = wrapMetrics(width: width, tabWidth: tabWidth)
    rows.setWrapping(
      RowLayout.Wrapping(
        width: width, tabWidth: tabWidth, version: content.version,
        lines: LineWraps(
          lines: rows.insertedCharacters.wrap(0..<text.lineCount, in: text, metrics)),
        inserted: LineWraps(
          lines: insertedWraps(rows.insertedSources, width: width, tabWidth: tabWidth))))
    return before
  }

  func rewrapEdited(_ content: SurfaceContent, _ unwrapped: RowLayout.Unwrapped) {
    guard let width = rows.wrapping?.width, let tabWidth = rows.wrapping?.tabWidth else { return }
    let text = content.text
    let metrics = wrapMetrics(width: width, tabWidth: tabWidth)
    let characters = rows.insertedCharacters
    rows.rewrap(unwrapped, version: content.version) {
      characters.wrap($0, in: text, metrics, resuming: $1)
    }
  }

  func wrapping(
    continuing previous: RowLayout.Wrapping?, placing insertions: [RowInsertion], kept: KeptInserted
  ) -> RowLayout.Wrapping? {
    guard var next = previous, let text = bodySite.sourceContent?.text, wraps(text) else {
      return nil
    }
    guard case .ends(let head, let tail) = kept.lines else { return next }
    let replaced = head..<(next.inserted.lineCount - tail)
    let end = kept.items - kept.itemsBefore + replaced.upperBound
    guard head < end || !replaced.isEmpty else { return next }
    var middle: [RowLayout.InsertedRef?] = []
    var before = 0
    for insertion in insertions where before < end {
      guard case .lines(let lines) = insertion.content else { continue }
      let (from, to) = (max(head, before), min(end, before + lines.count))
      if from < to {
        for line in lines[(from - before)..<(to - before)] {
          middle.append(line.line.map { RowLayout.InsertedRef(source: line.source, line: $0) })
        }
      }
      before += lines.count
    }
    next.inserted.replace(
      replaced, with: insertedWraps(middle, width: next.width, tabWidth: next.tabWidth))
    return next
  }

  func dropStaleWrapping() {
    guard let wrapping = rows.wrapping, let text = bodySite.sourceContent?.text else { return }
    if wrapWidth(lineCount: text.lineCount) != wrapping.width || wrapTabWidth != wrapping.tabWidth {
      rows.setWrapping(nil)
    }
  }

  func insertedWraps(
    _ refs: [RowLayout.InsertedRef?], width: Double, tabWidth: Double
  ) -> [WrappedLine?] {
    guard !refs.isEmpty else { return [] }
    guard !inserted.isEmpty else { return Array(repeating: nil, count: refs.count) }
    var metrics: LineWrap.Metrics?
    let characters = rows.insertedCharacters
    for sourceIndex in inserted.indices {
      guard refs.contains(where: { $0?.source == sourceIndex }) else { continue }
      let content = inserted[sourceIndex].content
      let owner = sourceIndex < rowSources.count ? rowSources[sourceIndex].value : nil
      var memo = inserted[sourceIndex].wraps
      inserted[sourceIndex].wraps = nil
      if memo?.matches(owner, width: width, tabWidth: tabWidth) != true {
        memo = SourceWraps(
          source: owner, width: width, tabWidth: tabWidth, lineCount: content.text.lineCount)
      }
      let resolved =
        metrics
        ?? {
          let created = wrapMetrics(width: width, tabWidth: tabWidth)
          metrics = created
          return created
        }()
      Self.fillSourceWraps(refs, source: sourceIndex, memo: &memo!) {
        characters.wrap($0, of: sourceIndex, in: content.text, resolved)
      }
      inserted[sourceIndex].wraps = memo
    }
    return Self.collectInsertedWraps(refs, from: inserted)
  }

  private nonisolated static func fillSourceWraps(
    _ refs: [RowLayout.InsertedRef?], source: Int, memo: inout SourceWraps,
    wrap: (Range<Int>) -> [WrappedLine?]
  ) {
    let slots = memo.slots.count
    var start = -1
    var end = -1
    for ref in refs {
      guard let ref, ref.source == source, ref.line >= 0, ref.line < slots, memo.claim(ref.line)
      else { continue }
      if ref.line == end {
        end += 1
        continue
      }
      if start >= 0 { memo.remember(start..<end, wrap(start..<end)) }
      (start, end) = (ref.line, ref.line + 1)
    }
    if start >= 0 { memo.remember(start..<end, wrap(start..<end)) }
  }

  private nonisolated static func collectInsertedWraps(
    _ refs: [RowLayout.InsertedRef?], from sources: [InsertedSource]
  ) -> [WrappedLine?] {
    var lines: [WrappedLine?] = []
    lines.reserveCapacity(refs.count)
    for ref in refs {
      guard let ref, sources.indices.contains(ref.source), let memo = sources[ref.source].wraps,
        ref.line >= 0, ref.line < memo.slots.count
      else {
        lines.append(nil)
        continue
      }
      lines.append(memo.wrap(ofLine: ref.line))
    }
    return lines
  }

  static func insertedBytes(_ insertions: [RowInsertion], in contents: [SurfaceContent]) -> [Int] {
    guard !contents.isEmpty else { return [] }
    var ends = Array(repeating: [Int](), count: contents.count)
    var ascending = Array(repeating: true, count: contents.count)
    for insertion in insertions {
      guard case .lines(let lines) = insertion.content else { continue }
      for line in lines {
        guard let row = line.line, contents.indices.contains(line.source) else { continue }
        let s = line.source
        if let last = ends[s].last, last == row {
          ends[s][ends[s].count - 1] = row + 1
          continue
        }
        if let last = ends[s].last, last > row { ascending[s] = false }
        ends[s].append(row)
        ends[s].append(row + 1)
      }
    }
    return contents.indices.map { s in
      let ranges = ends[s]
      guard !ranges.isEmpty else { return 0 }
      let text = contents[s].text
      guard ascending[s] else {
        return stride(from: 0, to: ranges.count, by: 2).reduce(0) {
          $0 + text.utf8Length(ofRows: ranges[$1]..<ranges[$1 + 1])
        }
      }
      let starts = text.utf8Starts(ofAscendingRows: ranges)
      var total = 0
      for index in stride(from: 0, to: starts.count, by: 2) {
        total += starts[index + 1] - starts[index]
      }
      return total
    }
  }
}

@MainActor
struct WeakRowSource {
  weak var value: (any SurfaceRowSource)?
}

struct InsertedSource {
  var content: SurfaceContent
  var bytes = 0
  var wraps: SourceWraps?
}

struct SourceWraps {
  weak var source: AnyObject?
  let width: Double
  let tabWidth: Double
  private(set) var slots: ContiguousArray<Int32>
  private(set) var wrapped: [WrappedLine] = []
  private var vacant: [Int32] = []

  static let unknown: Int32 = -2
  static let pending: Int32 = -1
  static let plain = Int32.max

  init(source: AnyObject?, width: Double, tabWidth: Double, lineCount: Int) {
    self.source = source
    self.width = width
    self.tabWidth = tabWidth
    slots = ContiguousArray(repeating: Self.unknown, count: lineCount)
  }

  func matches(_ source: AnyObject?, width: Double, tabWidth: Double) -> Bool {
    source != nil && self.source === source && self.width == width && self.tabWidth == tabWidth
  }

  mutating func claim(_ row: Int) -> Bool {
    guard slots[row] == Self.unknown else { return false }
    slots[row] = Self.pending
    return true
  }

  func wrap(ofLine row: Int) -> WrappedLine? {
    let slot = slots[row]
    return slot >= 0 && slot != Self.plain ? wrapped[Int(slot)] : nil
  }

  mutating func forget(_ rows: [Int]) {
    for row in rows where row < slots.count {
      if slots[row] >= 0, slots[row] != Self.plain { vacant.append(slots[row]) }
      slots[row] = Self.unknown
    }
  }

  mutating func remember(_ rows: Range<Int>, _ lines: [WrappedLine?]) {
    for (row, line) in zip(rows, lines) {
      guard let line else {
        slots[row] = Self.plain
        continue
      }
      if let slot = vacant.popLast() {
        slots[row] = slot
        wrapped[Int(slot)] = line
      } else {
        slots[row] = Int32(wrapped.count)
        wrapped.append(line)
      }
    }
  }
}
