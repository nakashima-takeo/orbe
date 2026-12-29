import Foundation

public struct TextEdit: Equatable, Sendable {
  public let range: NSRange
  public let replacement: ContiguousArray<UInt16>
  public var replacementLength: Int { replacement.count }

  public init(range: NSRange, replacement: ContiguousArray<UInt16>) {
    self.range = range
    self.replacement = replacement
  }

  public init(range: NSRange, replacement: String) {
    self.init(range: range, replacement: ContiguousArray(replacement.utf16))
  }

  public var newRange: NSRange { NSRange(location: range.location, length: replacementLength) }

  public func track(_ ranges: [NSRange]) -> [NSRange] {
    EditSweep([self]).track(ranges)
  }

  public func narrowed(replacing old: ContiguousArray<UInt16>) -> TextEdit {
    guard !old.isEmpty, replacementLength > 0 else { return self }
    let new = replacement
    let limit = min(old.count, new.count)
    var prefix = 0
    while prefix < limit, old[prefix] == new[prefix] { prefix += 1 }
    if prefix > 0, UTF16.isLeadSurrogate(old[prefix - 1]) { prefix -= 1 }
    var suffix = 0
    while suffix < limit - prefix, old[old.count - 1 - suffix] == new[new.count - 1 - suffix] {
      suffix += 1
    }
    if suffix > 0, UTF16.isTrailSurrogate(old[old.count - suffix]) { suffix -= 1 }
    guard prefix > 0 || suffix > 0 else { return self }
    return TextEdit(
      range: NSRange(location: range.location + prefix, length: old.count - prefix - suffix),
      replacement: ContiguousArray(new[prefix..<(new.count - suffix)]))
  }

  public func track(_ set: IndexSet) -> IndexSet {
    EditSweep([self]).track(set)
  }

  public var change: Int { replacementLength - range.length }
}

public struct EditSweep: Sendable {
  public let edits: [TextEdit]

  public init(_ edits: [TextEdit]) {
    self.edits = edits
    var chains: [Int] = []
    chains.reserveCapacity(edits.count)
    for (k, edit) in edits.enumerated() {
      let before = k > 0 && Self.ends(edits[k - 1], at: edit.range.location) ? chains[k - 1] : 0
      chains.append(edit.range.length == 0 ? edit.change + before : before)
    }
    self.chains = chains
  }

  private let chains: [Int]

  private static func ends(_ edit: TextEdit, at point: Int) -> Bool {
    (edit.range.length == 0 && edit.range.location == point)
      || (edit.replacementLength == 0 && NSMaxRange(edit.range) == point)
  }

  public static func batches(applied edits: some Sequence<TextEdit>) -> [EditSweep] {
    var runs: [[TextEdit]] = []
    var run: [TextEdit] = []
    for edit in edits {
      if let previous = run.last,
        NSMaxRange(edit.range) > previous.range.location
          || (edit.range.length == 0 && previous.range.length == 0
            && edit.range.location == previous.range.location)
      {
        runs.append(run)
        run = []
      }
      run.append(edit)
    }
    if !run.isEmpty { runs.append(run) }
    return runs.map { EditSweep($0.reversed()) }
  }

  public func map(_ offsets: [Int]) -> [Int] {
    var result = offsets
    var next = 0
    var delta = 0
    for index in offsets.indices.sorted(by: { offsets[$0] < offsets[$1] }) {
      let offset = offsets[index]
      while next < edits.count, NSMaxRange(edits[next].range) <= offset {
        delta += edits[next].change
        next += 1
      }
      if next < edits.count, edits[next].range.location < offset {
        let edit = edits[next]
        result[index] =
          edit.replacementLength > 0
          ? edit.range.location + delta + edit.replacementLength
          : edit.range.location + delta - insertionsAfter(edit.range.location, before: next)
      } else {
        result[index] = offset + delta - insertionsAfter(offset, before: next)
      }
    }
    return result
  }

  public func trackEach(_ ranges: [NSRange]) -> [NSRange?] {
    var next = 0
    var delta = 0
    return ranges.map { item in
      while next < edits.count, NSMaxRange(edits[next].range) <= item.location {
        delta += edits[next].change
        next += 1
      }
      if next < edits.count, edits[next].range.location < NSMaxRange(item) { return nil }
      let shift = item.length == 0 ? delta - insertionsAfter(item.location, before: next) : delta
      return NSRange(location: item.location + shift, length: item.length)
    }
  }

  private func insertionsAfter(_ point: Int, before next: Int) -> Int {
    next > 0 && Self.ends(edits[next - 1], at: point) ? chains[next - 1] : 0
  }

  public func track(_ ranges: [NSRange]) -> [NSRange] {
    trackEach(ranges).compactMap { $0 }
  }

  public func track(_ set: IndexSet) -> IndexSet {
    guard !edits.isEmpty else { return set }
    var touches = [Bool](repeating: false, count: edits.count)
    var memberAtEnd = false
    for i in edits.indices.reversed() {
      let range = edits[i].range
      let end = NSMaxRange(range)
      if i + 1 < edits.count, end == edits[i + 1].range.location {
        memberAtEnd = edits[i + 1].replacementLength > 0 ? touches[i + 1] : memberAtEnd
      } else {
        memberAtEnd = set.contains(end)
      }
      touches[i] = memberAtEnd || set.intersects(integersIn: max(0, range.location - 1)..<end)
    }
    var result = IndexSet()
    var delta = 0
    var copied = 0
    func copy(upTo end: Int?) {
      let upper = end ?? Int.max
      guard copied < upper else { return }
      for piece in set.rangeView(of: copied..<upper) {
        result.insert(integersIn: (piece.lowerBound + delta)..<(piece.upperBound + delta))
      }
    }
    for (i, edit) in edits.enumerated() {
      copy(upTo: edit.range.location)
      let start = edit.range.location + delta
      if touches[i], edit.replacementLength > 0 {
        result.insert(integersIn: start..<(start + edit.replacementLength))
      }
      delta += edit.change
      copied = NSMaxRange(edit.range)
    }
    copy(upTo: nil)
    return result
  }
}
