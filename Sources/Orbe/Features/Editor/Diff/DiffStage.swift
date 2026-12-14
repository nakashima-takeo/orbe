import Foundation
import OrbeEditorCore

/// 差分のステージ区分（`numberSelectGroup` の値も兼ねる）。
enum DiffStageBucket: Int, Equatable, Hashable, Sendable {
  case staged = 0
  case unstaged = 1
}

/// 選択行の版側（古い側か新しい側か）。
enum DiffLineSide: Equatable, Hashable, Sendable {
  case old
  case new
}

/// 見出しの進捗リングへ渡すハンク進捗比（`0 < staged < total` のときだけ作る）。
struct DiffStageProgress: Equatable, Sendable {
  let staged: Int
  let total: Int
}

/// 1 ファイル内の変更行選択状態。
struct DiffLineSelection: Equatable {
  struct SelectableRow: Equatable, Hashable, Sendable {
    let side: DiffLineSide
    let line: Int
  }

  let key: EditorDiff.Key
  let bucket: DiffStageBucket
  /// 0 始まり（`staged`: HEAD、`unstaged`: index）。
  var oldLines: Set<Int>
  /// 0 始まり（`staged`: index、`unstaged`: 作業ツリー）。
  var newLines: Set<Int>
  var anchor: SelectableRow?

  var count: Int { oldLines.count + newLines.count }
  var isEmpty: Bool { oldLines.isEmpty && newLines.isEmpty }
  var patchSelection: LinePatch.Selection {
    LinePatch.Selection(oldLines: oldLines, newLines: newLines)
  }

  func contains(_ row: SelectableRow) -> Bool {
    switch row.side {
    case .old: oldLines.contains(row.line)
    case .new: newLines.contains(row.line)
    }
  }

  mutating func insert(_ row: SelectableRow) {
    switch row.side {
    case .old: oldLines.insert(row.line)
    case .new: newLines.insert(row.line)
    }
  }

  mutating func remove(_ row: SelectableRow) {
    switch row.side {
    case .old: oldLines.remove(row.line)
    case .new: newLines.remove(row.line)
    }
  }
}

/// ガターボタンまたは選択バナーから発行される部分操作。
struct DiffStageAction: Equatable, Sendable {
  enum Operation: Equatable, Sendable {
    case stage
    case unstage
    case discard
  }

  /// ハンク操作は範囲のまま O(1) で保持し、実行時だけ `LinePatch.Selection` へ展開する。
  enum Target: Equatable, Sendable {
    case hunk(old: Range<Int>, new: Range<Int>)
    case lines(LinePatch.Selection)
  }

  let bucket: DiffStageBucket
  let operation: Operation
  let target: Target

  init(
    bucket: DiffStageBucket, operation: Operation, oldRange: Range<Int>, newRange: Range<Int>
  ) {
    self.bucket = bucket
    self.operation = operation
    self.target = .hunk(old: oldRange, new: newRange)
  }

  init(bucket: DiffStageBucket, operation: Operation, selection: LinePatch.Selection) {
    self.bucket = bucket
    self.operation = operation
    self.target = .lines(selection)
  }

  var isSelectedLines: Bool {
    if case .lines = target { true } else { false }
  }

  var lineCount: Int {
    switch target {
    case .hunk(let old, let new):
      old.count + new.count
    case .lines(let selection):
      selection.oldLines.count + selection.newLines.count
    }
  }

  var selection: LinePatch.Selection {
    switch target {
    case .hunk(let old, let new):
      LinePatch.Selection(oldLines: Set(old), newLines: Set(new))
    case .lines(let selection):
      selection
    }
  }
}

/// 差分のステージ操作・片側不在の末尾改行センチネル除外・3 層座標写像の純関数群。
enum DiffStage {
  /// 片側本文の在否と、片側不在時に使う有効行上限（末尾 `\n` センチネル行を除いた行数）。
  enum SideText: Equatable, Sendable {
    case absent
    case empty
    case nonEmpty(oneSidedLimit: Int)

    init(_ rope: TextRope?) {
      guard let rope else {
        self = .absent
        return
      }
      if rope.length == 0 {
        self = .empty
        return
      }
      let count = rope.lineCount
      self = .nonEmpty(oneSidedLimit: rope.lineStart(count - 1) == rope.length ? count - 1 : count)
    }

    init(_ text: String?) {
      guard let text else {
        self = .absent
        return
      }
      if text.isEmpty {
        self = .empty
        return
      }
      var count = 1
      for byte in text.utf8 where byte == 0x0A { count += 1 }
      self = .nonEmpty(oneSidedLimit: text.utf8.last == 0x0A ? count - 1 : count)
    }

    /// 相手側が不在のときに実在側へ課す有効行上限（自身が不在なら `nil`）。
    var oneSidedLimit: Int? {
      switch self {
      case .absent: nil
      case .empty: 1
      case .nonEmpty(let limit): limit
      }
    }
  }

  /// 1 区分（`old ↔ new`）の有効な変更行上限。
  /// 片側不在時は実在側の末尾 `\n` センチネル行を除外し、両側実在で片側が空ファイル（`""`）のときは空側の上限を 0 とする。
  struct ValidLines: Equatable, Sendable {
    /// 古い側の有効行上限（`nil` は制限なし、数値 `n` は `0..<n` が有効）。
    let oldLimit: Int?
    /// 新しい側の有効行上限（`nil` は制限なし、数値 `n` は `0..<n` が有効）。
    let newLimit: Int?

    static let unrestricted = ValidLines(oldLimit: nil, newLimit: nil)

    init(oldLimit: Int? = nil, newLimit: Int? = nil) {
      self.oldLimit = oldLimit
      self.newLimit = newLimit
    }

    init(old: SideText, new: SideText) {
      switch (old, new) {
      case (.absent, .absent):
        oldLimit = nil
        newLimit = nil
      case (.absent, .empty):
        oldLimit = nil
        newLimit = 1
      case (.absent, .nonEmpty(let limit)):
        oldLimit = nil
        newLimit = limit
      case (.empty, .absent):
        oldLimit = 1
        newLimit = nil
      case (.nonEmpty(let limit), .absent):
        oldLimit = limit
        newLimit = nil
      case (.empty, .empty):
        oldLimit = 0
        newLimit = 0
      case (.empty, .nonEmpty):
        oldLimit = 0
        newLimit = nil
      case (.nonEmpty, .empty):
        oldLimit = nil
        newLimit = 0
      case (.nonEmpty, .nonEmpty):
        oldLimit = nil
        newLimit = nil
      }
    }

    init(old: TextRope?, new: TextRope?) {
      self.init(old: SideText(old), new: SideText(new))
    }

    func validOld(_ range: Range<Int>) -> Range<Int> {
      guard let limit = oldLimit else { return range }
      return min(range.lowerBound, limit)..<min(range.upperBound, limit)
    }

    func validNew(_ range: Range<Int>) -> Range<Int> {
      guard let limit = newLimit else { return range }
      return min(range.lowerBound, limit)..<min(range.upperBound, limit)
    }

    func isValidOld(_ line: Int) -> Bool {
      oldLimit.map { line < $0 } ?? true
    }

    func isValidNew(_ line: Int) -> Bool {
      newLimit.map { line < $0 } ?? true
    }
  }

  /// 2 層または 3 層のステージ構成と有効行範囲。
  enum Mode: Equatable {
    case twoWay(bucket: DiffStageBucket, valid: ValidLines)
    case layered(stagedValid: ValidLines, unstagedValid: ValidLines)
  }

  /// ガターと行番号選択の構築へ渡す文脈。
  struct Context: Equatable {
    let mode: Mode
    let selection: DiffLineSelection?
  }

  /// 座標写像と行選択計算の入力（並び計画・ステージ構成・表示形態）。
  struct Layout: Equatable {
    let plan: EditorDiff.RowPlan
    let mode: Mode
    let isSide: Bool
    let isLeft: Bool

    init(plan: EditorDiff.RowPlan, mode: Mode, isSide: Bool, isLeft: Bool = false) {
      self.plan = plan
      self.mode = mode
      self.isSide = isSide
      self.isLeft = isLeft
    }
  }

  /// ハンク範囲に操作可能な有効行が 1 行以上含まれるか（O(1)）。
  static func hasValidLines(old: Range<Int>, new: Range<Int>, valid: ValidLines) -> Bool {
    !valid.validOld(old).isEmpty || !valid.validNew(new).isEmpty
  }

  /// 3 層差分の有効ハンク数から進捗比を算出する（`staged > 0 && unstaged > 0` のときだけ返す）。
  static func stageProgress(
    segments: [DiffLayers.Segment], stagedValid: ValidLines, unstagedValid: ValidLines
  ) -> DiffStageProgress? {
    var staged = 0
    var unstaged = 0
    for seg in segments {
      switch seg.kind {
      case .staged:
        if hasValidLines(old: seg.head, new: seg.index, valid: stagedValid) { staged += 1 }
      case .unstaged:
        if hasValidLines(old: seg.index, new: seg.worktree, valid: unstagedValid) { unstaged += 1 }
      case .overlap(let sHunks, let uHunks):
        for hunk in sHunks
        where hasValidLines(old: hunk.oldLines, new: hunk.newLines, valid: stagedValid) {
          staged += 1
        }
        for hunk in uHunks
        where hasValidLines(old: hunk.oldLines, new: hunk.newLines, valid: unstagedValid) {
          unstaged += 1
        }
      }
    }
    guard staged > 0, unstaged > 0 else { return nil }
    return DiffStageProgress(staged: staged, total: staged + unstaged)
  }

  /// ハンク有効範囲と現在の選択が 1 行以上交差するか（要素数の少ない側を走査）。
  static func intersects(
    selection: DiffLineSelection?, bucket: DiffStageBucket, old: Range<Int>, new: Range<Int>,
    valid: ValidLines
  ) -> Bool {
    guard let selection, !selection.isEmpty, selection.bucket == bucket else { return false }
    return rangeIntersects(valid.validOld(old), selection.oldLines)
      || rangeIntersects(valid.validNew(new), selection.newLines)
  }

  private static func rangeIntersects(_ range: Range<Int>, _ lines: Set<Int>) -> Bool {
    guard !range.isEmpty, !lines.isEmpty else { return false }
    if lines.count <= range.count {
      return lines.contains(where: { range.contains($0) })
    }
    return range.contains(where: { lines.contains($0) })
  }
}
