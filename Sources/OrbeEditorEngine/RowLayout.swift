import Foundation
import OrbeEditorCore

struct RowLayout: Sendable {
  enum Content: Sendable {
    case lines([InsertedLine])
    case zone(ObjectIdentifier)
    case gap(ObjectIdentifier)
    case rowBand(Int)
  }

  let lineHeight: Double
  private(set) var boundaries: [Int] = []
  private(set) var heights: [Double] = []
  private(set) var contents: [Content] = []
  private(set) var insertedStarts: [Int] = []
  private(set) var insertedCount = 0
  private(set) var prefix: [Double] = [0]
  private(set) var hasZones = false
  private(set) var hasGaps = false
  private(set) var hasRowBands = false
  private(set) var hasLeadingMarks = false
  private(set) var hasNumberSelect = false
  private var zoneBlocks: [ObjectIdentifier: Int] = [:]
  private(set) var spans: [LineSpan] = []
  private var settledNumberMax = 0
  private(set) var wrapping: Wrapping?
  private(set) var version = 0
  private(set) var folds = Folds()
  private(set) var bandHeight = 0.0
  private(set) var insertedCharacters = PlacedInsertedCharacters()

  init(lineHeight: Double) {
    self.lineHeight = lineHeight
  }

  static let slack = 1e-9

  mutating func replace(
    _ blocks: [Block], spans: [LineSpan], folds: [Range<Int>] = [], wrapping: Wrapping?
  ) {
    let keepsLines =
      wrapping.map { next in
        self.wrapping.map {
          $0.version == next.version && $0.width == next.width && $0.tabWidth == next.tabWidth
        } ?? false
      } ?? (self.wrapping == nil)
    self.spans = spans
    boundaries = []
    heights = []
    contents = []
    insertedStarts = []
    boundaries.reserveCapacity(blocks.count)
    heights.reserveCapacity(blocks.count)
    contents.reserveCapacity(blocks.count)
    insertedStarts.reserveCapacity(blocks.count)
    var inserted = 0
    zoneBlocks = [:]
    hasGaps = false
    hasRowBands = false
    for (index, block) in blocks.enumerated() {
      boundaries.append(block.line)
      heights.append(block.height)
      contents.append(block.content)
      insertedStarts.append(inserted)
      switch block.content {
      case .lines(let lines): inserted += lines.count
      case .zone(let id): zoneBlocks[id] = index
      case .gap: hasGaps = true
      case .rowBand: hasRowBands = true
      }
    }
    insertedCount = inserted
    hasZones = !zoneBlocks.isEmpty
    precondition(
      wrapping.map { $0.inserted.lineCount == inserted } ?? true, "差し込んだ行の木は塊の列の差し込んだ行のもの")
    self.wrapping = wrapping
    settleHeights()
    hasLeadingMarks =
      spans.contains { $0.markGroup != nil }
      || contents.contains {
        guard case .lines(let lines) = $0 else { return false }
        return lines.contains { $0.markGroup != nil && $0.line != nil }
      }
    hasNumberSelect =
      spans.contains { $0.numberSelectGroup != nil }
      || contents.contains {
        guard case .lines(let lines) = $0 else { return false }
        return lines.contains { $0.numberSelectGroup != nil && $0.line != nil }
      }
    settleNumbers()
    let lines = self.wrapping?.lines
    self.folds.replace(folds, inherits: keepsLines) { lines?.height(before: $0) ?? $0 }
    version += 1
  }

  mutating func setBandHeight(_ height: Double) {
    guard height != bandHeight else { return }
    bandHeight = height
    version += 1
  }

  var count: Int { boundaries.count }

  var isEmpty: Bool { boundaries.isEmpty }

  mutating func shift(_ edits: [TextEdit], in before: TextRope) -> Unwrapped? {
    guard
      !boundaries.isEmpty || !spans.isEmpty || wrapping != nil || hasFolds
        || !insertedCharacters.characters.isEmpty, !edits.isEmpty
    else { return nil }
    let sorted = edits.sorted { $0.range.location < $1.range.location }
    let changes = LineChange.of(sorted, in: before)
    let unwrapped = wrapping != nil ? unwrap(changes, in: before) : nil
    var moved = insertedCharacters.track(through: sorted, in: before)
    defer { if moved { version += 1 } }
    guard !boundaries.isEmpty || !spans.isEmpty || hasFolds else { return unwrapped }
    let shift = LineShift(changes: changes, before: before)
    if shift.apply(to: &boundaries) { moved = true }
    if shift.apply(to: &spans) {
      settleNumbers()
      moved = true
    }
    if hasFolds {
      var touched = IndexSet()
      for change in changes {
        touched.insert(
          integersIn: folds.touching(change.rows.lowerBound...(change.rows.upperBound + 1)))
      }
      let lines = wrapping?.lines
      if folds.shift(shift, settling: touched, height: { lines?.height(before: $0) ?? $0 }) {
        moved = true
      }
    }
    return unwrapped
  }

  mutating func updateInsertedCharacters(_ update: (inout PlacedInsertedCharacters) -> Bool) {
    if update(&insertedCharacters) { version += 1 }
  }

  func block(ofZone id: ObjectIdentifier) -> Int? { zoneBlocks[id] }

  func block(ofGap id: ObjectIdentifier) -> Int? {
    guard hasGaps else { return nil }
    return contents.firstIndex {
      if case .gap(id) = $0 { return true }
      return false
    }
  }

  func block(ofZoneOrGap id: ObjectIdentifier) -> Int? {
    block(ofZone: id) ?? block(ofGap: id)
  }

  func otherNumberMax(lineCount: Int) -> Int {
    guard let last = spans.last, let number = last.otherNumber, lineCount > last.line else {
      return settledNumberMax
    }
    return max(settledNumberMax, number + lineCount - 1 - last.line)
  }

  private mutating func settleFolds(_ indices: IndexSet? = nil) {
    guard hasFolds else { return }
    let lines = wrapping?.lines
    folds.settle(indices ?? IndexSet(integersIn: 0..<folds.count)) {
      lines?.height(before: $0) ?? $0
    }
  }

  private mutating func settleFolds(touching lines: ClosedRange<Int>) {
    guard hasFolds else { return }
    let touched = folds.touching(lines)
    if !touched.isEmpty { settleFolds(IndexSet(integersIn: touched)) }
  }

  private mutating func settleNumbers() {
    settledNumberMax = Self.settledNumberMax(contents: contents, spans: spans)
  }
}

extension RowLayout {
  mutating func setWrapping(_ wrapping: Wrapping?) {
    precondition(
      wrapping.map { $0.inserted.lineCount == insertedCount } ?? true,
      "差し込んだ行の木は塊の列の差し込んだ行のもの")
    self.wrapping = wrapping
    settleHeights()
    settleFolds()
    version += 1
  }

  mutating func setHeights(_ changed: [Int: Double]) {
    guard !changed.isEmpty else { return }
    for (index, height) in changed {
      if case .lines = contents[index] { preconditionFailure("差し込んだ行の列の高さは行の高さの合計で決まる") }
      heights[index] = height
    }
    settlePrefix()
    version += 1
  }

  mutating func setBlankSegments(
    lines: Range<Int>, _ lineRuns: [BlankRun], inserted: Range<Int>, _ insertedRuns: [BlankRun]
  ) {
    let changedLines = wrapping?.lines.setBlankSegments(lines, lineRuns) ?? false
    let changedInserted = wrapping?.inserted.setBlankSegments(inserted, insertedRuns) ?? false
    guard changedLines || changedInserted else { return }
    version += 1
    if changedLines { settleFolds(touching: lines.lowerBound...lines.upperBound) }
    guard changedInserted else { return }
    let start = Self.count(insertedStarts, atOrBelow: inserted.lowerBound) - 1
    let end = Self.count(insertedStarts, atOrBelow: inserted.upperBound - 1)
    settleLineHeights(ofBlocks: start..<end)
    for index in start..<heights.count { prefix[index + 1] = prefix[index] + heights[index] }
  }

  mutating func resetItemHeights() {
    guard wrapping != nil else { return }
    wrapping?.lines.resetHeights()
    wrapping?.inserted.resetHeights()
    settleHeights()
    settleFolds()
    version += 1
  }

  private mutating func settleHeights() {
    settleLineHeights(ofBlocks: 0..<contents.count)
    settlePrefix()
  }

  private mutating func settleLineHeights(ofBlocks blocks: Range<Int>) {
    guard let first = blocks.first else { return }
    guard let inserted = wrapping?.inserted else {
      for index in blocks {
        if case .lines(let lines) = contents[index] {
          heights[index] = Double(lines.count) * lineHeight
        }
      }
      return
    }
    var cursor = LineWraps.Cursor(inserted, from: insertedStarts[first])
    for index in blocks {
      guard case .lines(let lines) = contents[index] else { continue }
      if lines.count > Self.readLimit {
        heights[index] = Double(height(inBlock: index, lines: lines.count)) * lineHeight
        cursor = LineWraps.Cursor(inserted, from: insertedStarts[index] + lines.count)
        continue
      }
      var (left, sum) = (lines.count, 0)
      while left > 0, cursor.count > 0 {
        let taken = min(left, cursor.count)
        sum += taken * cursor.height
        cursor.advance(taken)
        left -= taken
      }
      heights[index] = Double(sum) * lineHeight
    }
  }

  static let readLimit = 32

  private mutating func settlePrefix() {
    prefix = [0]
    prefix.reserveCapacity(heights.count + 1)
    for height in heights { prefix.append(prefix[prefix.count - 1] + height) }
  }

  private mutating func unwrap(_ changes: [LineChange], in before: TextRope) -> Unwrapped? {
    guard let lineCount = wrapping?.lines.lineCount else { return nil }
    if lineCount != before.lineCount {
      setWrapping(nil)
      return nil
    }
    var unwrapped = Unwrapped()
    var edits: [(lines: Range<Int>, with: [WrappedLine?])] = []
    planUnwrap(changes, in: before, into: &unwrapped, &edits)
    unwrapped.placements = insertedCharacters.placements
    wrapping?.lines.replace(edits)
    unwrapped.changed = !edits.isEmpty
    return unwrapped
  }

  mutating func rewrap(
    _ unwrapped: Unwrapped, version: Int, _ wrap: (Range<Int>, LineWrap.Resume?) -> [WrappedLine?]
  ) {
    guard wrapping != nil else { return }
    let resumes = insertedCharacters.placements == unwrapped.placements
    var edits: [(lines: Range<Int>, with: [WrappedLine?])] = []
    for (range, resume) in zip(unwrapped.lines, unwrapped.resumes) {
      let lines = wrap(range, resumes ? resume : nil)
      if lines.contains(where: { $0 != nil }) { edits.append((range, lines)) }
    }
    wrapping?.version = version
    if unwrapped.changed || !edits.isEmpty { replaceWraps(lines: edits) }
  }

  mutating func replaceWraps(
    lines: [(lines: Range<Int>, with: [WrappedLine?])],
    inserted: [(lines: Range<Int>, with: [WrappedLine?])] = []
  ) {
    wrapping?.lines.replace(lines)
    for edit in lines { settleFolds(touching: edit.lines.lowerBound...edit.lines.upperBound) }
    if !inserted.isEmpty {
      wrapping?.inserted.replace(inserted)
      settleHeights()
    }
    version += 1
  }
}
