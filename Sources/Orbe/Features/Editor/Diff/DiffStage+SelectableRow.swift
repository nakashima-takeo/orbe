import Foundation
import OrbeEditorCore

struct DiffLineSelection: Equatable {
  enum SelectableRow: Equatable, Hashable, Sendable {
    case old(Int)
    case new(Int)
    case pair(old: Int, new: Int)

    init?(old: Int?, new: Int?) {
      switch (old, new) {
      case (let old?, let new?): self = .pair(old: old, new: new)
      case (let old?, nil): self = .old(old)
      case (nil, let new?): self = .new(new)
      case (nil, nil): return nil
      }
    }

    var old: Int? {
      switch self {
      case .old(let line), .pair(let line, _): line
      case .new: nil
      }
    }

    var new: Int? {
      switch self {
      case .new(let line), .pair(_, let line): line
      case .old: nil
      }
    }
  }

  let key: EditorDiff.Key
  let bucket: DiffStageBucket
  private(set) var oldLines: Set<Int>
  private(set) var newLines: Set<Int>
  private(set) var count: Int
  var anchor: SelectableRow?

  init(
    key: EditorDiff.Key, bucket: DiffStageBucket, oldLines: Set<Int> = [],
    newLines: Set<Int> = [], anchor: SelectableRow? = nil, in lines: LineCorrespondence
  ) {
    self.key = key
    self.bucket = bucket
    self.oldLines = oldLines
    self.newLines = newLines
    self.anchor = anchor
    count = Self.count(oldLines, newLines, in: lines)
  }

  var isEmpty: Bool { oldLines.isEmpty && newLines.isEmpty }
  var patchSelection: LinePatch.Selection {
    LinePatch.Selection(oldLines: oldLines, newLines: newLines)
  }

  func contains(_ row: SelectableRow) -> Bool {
    (row.old.map(oldLines.contains) ?? true) && (row.new.map(newLines.contains) ?? true)
  }

  mutating func insert(_ rows: some Sequence<SelectableRow>, in lines: LineCorrespondence) {
    for row in rows {
      if let old = row.old { oldLines.insert(old) }
      if let new = row.new { newLines.insert(new) }
    }
    count = Self.count(oldLines, newLines, in: lines)
  }

  mutating func remove(_ rows: some Sequence<SelectableRow>, in lines: LineCorrespondence) {
    for row in rows {
      if let old = row.old { oldLines.remove(old) }
      if let new = row.new { newLines.remove(new) }
    }
    count = Self.count(oldLines, newLines, in: lines)
  }

  func joiningPairs(in lines: LineCorrespondence) -> DiffLineSelection {
    DiffLineSelection(
      key: key, bucket: bucket,
      oldLines: oldLines.union(newLines.compactMap(lines.oldLine(pairedWithNew:))),
      newLines: newLines.union(oldLines.compactMap(lines.newLine(pairedWithOld:))),
      anchor: anchor.map { $0.joined(in: lines) }, in: lines)
  }

  private static func count(
    _ old: Set<Int>, _ new: Set<Int>, in lines: LineCorrespondence
  ) -> Int {
    guard !old.isEmpty, !new.isEmpty else { return old.count + new.count }
    let joined = old.count { lines.newLine(pairedWithOld: $0).map(new.contains) ?? false }
    return old.count + new.count - joined
  }
}

extension DiffLineSelection.SelectableRow {
  func joined(in lines: LineCorrespondence) -> Self {
    switch self {
    case .old(let old):
      lines.newLine(pairedWithOld: old).map { .pair(old: old, new: $0) } ?? self
    case .new(let new):
      lines.oldLine(pairedWithNew: new).map { .pair(old: $0, new: new) } ?? self
    case .pair: self
    }
  }

  func part(_ side: DiffLineSide?) -> Self? {
    switch side {
    case .old: old.map { .old($0) }
    case .new: new.map { .new($0) }
    case nil: self
    }
  }

  func valid(in valid: DiffStage.ValidLines) -> Self? {
    Self(
      old: old.flatMap { valid.isValidOld($0) ? $0 : nil },
      new: new.flatMap { valid.isValidNew($0) ? $0 : nil })
  }
}

extension DiffRows.StageHunkMap {
  func row(old: Int? = nil, new: Int? = nil) -> DiffLineSelection.SelectableRow? {
    DiffLineSelection.SelectableRow(old: old, new: new)?.valid(in: valid)
  }
}
