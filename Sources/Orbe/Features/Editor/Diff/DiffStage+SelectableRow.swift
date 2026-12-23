import Foundation
import OrbeEditorCore

/// 1 ファイル内の変更行選択状態。
struct DiffLineSelection: Equatable {
  /// 行番号の列で選ぶ単位——片側の行か、インラインで 1 行に出す対（両側の行）。
  enum SelectableRow: Equatable, Hashable, Sendable {
    case old(Int)
    case new(Int)
    case pair(old: Int, new: Int)

    /// 古い側の行 `old` と新しい側の行 `new` のうち、在る側（どちらも無ければ nil）。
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
  /// 0 始まり（`staged`: HEAD、`unstaged`: index）。
  private(set) var oldLines: Set<Int>
  /// 0 始まり（`staged`: index、`unstaged`: 作業ツリー）。
  private(set) var newLines: Set<Int>
  /// 選んだ行の数。両側とも選んだ対は 1 行。
  private(set) var count: Int
  var anchor: SelectableRow?

  /// `lines` は、区分の行の対応。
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

  /// `row` の行を（対なら両側とも）選んでいるか。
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

  /// 選んだ行と起点を、対の両側へ広げたもの。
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
  /// 片側の行が対の行なら、対の両側。
  func joined(in lines: LineCorrespondence) -> Self {
    switch self {
    case .old(let old):
      lines.newLine(pairedWithOld: old).map { .pair(old: old, new: $0) } ?? self
    case .new(let new):
      lines.oldLine(pairedWithNew: new).map { .pair(old: $0, new: new) } ?? self
    case .pair: self
    }
  }

  /// 側 `side` の行（その側が無ければ nil。`side` が nil なら、この行のまま）。
  func part(_ side: DiffLineSide?) -> Self? {
    switch side {
    case .old: old.map { .old($0) }
    case .new: new.map { .new($0) }
    case nil: self
    }
  }

  /// 有効な側（どちらも無効なら nil）。
  func valid(in valid: DiffStage.ValidLines) -> Self? {
    Self(
      old: old.flatMap { valid.isValidOld($0) ? $0 : nil },
      new: new.flatMap { valid.isValidNew($0) ? $0 : nil })
  }
}

extension DiffRows.StageHunkMap {
  /// 古い側の行 `old` と新しい側の行 `new`（版行番号。対なら両方）で選べるもの。有効な行が無ければ nil。
  func row(old: Int? = nil, new: Int? = nil) -> DiffLineSelection.SelectableRow? {
    DiffLineSelection.SelectableRow(old: old, new: new)?.valid(in: valid)
  }
}
