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

  let bucket: DiffStageBucket
  let operation: Operation
  let selection: LinePatch.Selection
  let isSelectedLines: Bool
  let lineCount: Int
}

/// 差分のステージ操作・片側不在の末尾改行センチネル除外・3 層座標写像の純関数群。
enum DiffStage {
  /// 1 区分（`old ↔ new`）の有効な変更行上限（片側不在時の末尾改行センチネル行を除外する）。
  struct ValidLines: Equatable, Sendable {
    /// 古い側の有効行上限（`nil` は両側実在＝制限なし、数値 `n` は `0..<n` が有効）。
    let oldLimit: Int?
    /// 新しい側の有効行上限（`nil` は両側実在＝制限なし、数値 `n` は `0..<n` が有効）。
    let newLimit: Int?

    static let unrestricted = ValidLines(oldLimit: nil, newLimit: nil)

    init(oldLimit: Int? = nil, newLimit: Int? = nil) {
      self.oldLimit = oldLimit
      self.newLimit = newLimit
    }

    /// `TextRope` ペアから構築（片側不在のときだけ実在側の末尾 `\n` センチネル行を除外する）。
    init(old: TextRope?, new: TextRope?) {
      switch (old, new) {
      case (let old?, nil):
        oldLimit = Self.limit(of: old)
        newLimit = nil
      case (nil, let new?):
        oldLimit = nil
        newLimit = Self.limit(of: new)
      default:
        oldLimit = nil
        newLimit = nil
      }
    }

    /// `String` ペアから構築（片側不在のときだけ実在側の末尾 `\n` センチネル行を除外する）。
    init(oldText: String?, newText: String?) {
      switch (oldText, newText) {
      case (let old?, nil):
        oldLimit = Self.limit(of: old)
        newLimit = nil
      case (nil, let new?):
        oldLimit = nil
        newLimit = Self.limit(of: new)
      default:
        oldLimit = nil
        newLimit = nil
      }
    }

    static func limit(of rope: TextRope) -> Int {
      if rope.length == 0 { return 1 }
      let count = rope.lineCount
      return rope.lineStart(count - 1) == rope.length ? count - 1 : count
    }

    static func limit(of text: String) -> Int {
      if text.isEmpty { return 1 }
      let count = text.utf8.reduce(1) { $0 + ($1 == 0x0A ? 1 : 0) }
      return text.utf8.last == 0x0A ? count - 1 : count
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

    func validLines(for bucket: DiffStageBucket) -> ValidLines {
      switch self {
      case .twoWay(_, let valid): valid
      case .layered(let stagedValid, let unstagedValid):
        bucket == .staged ? stagedValid : unstagedValid
      }
    }
  }

  /// ガターと行番号選択の構築へ渡す文脈。
  struct Context: Equatable {
    let mode: Mode
    let selection: DiffLineSelection?

    func validLines(for bucket: DiffStageBucket) -> ValidLines {
      mode.validLines(for: bucket)
    }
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

  /// ハンク範囲から有効な変更行だけの `LinePatch.Selection` を組む（有効行 0 件なら `nil`）。
  static func validSelection(old: Range<Int>, new: Range<Int>, valid: ValidLines)
    -> LinePatch.Selection?
  {
    let oldRange = valid.validOld(old)
    let newRange = valid.validNew(new)
    guard !oldRange.isEmpty || !newRange.isEmpty else { return nil }
    return LinePatch.Selection(oldLines: Set(oldRange), newLines: Set(newRange))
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
        if validSelection(old: seg.head, new: seg.index, valid: stagedValid) != nil {
          staged += 1
        }
      case .unstaged:
        if validSelection(old: seg.index, new: seg.worktree, valid: unstagedValid) != nil {
          unstaged += 1
        }
      case .overlap(let sHunks, let uHunks):
        for hunk in sHunks
        where validSelection(old: hunk.oldLines, new: hunk.newLines, valid: stagedValid) != nil {
          staged += 1
        }
        for hunk in uHunks
        where validSelection(old: hunk.oldLines, new: hunk.newLines, valid: unstagedValid) != nil {
          unstaged += 1
        }
      }
    }
    guard staged > 0, unstaged > 0 else { return nil }
    return DiffStageProgress(staged: staged, total: staged + unstaged)
  }

  /// ハンク有効範囲と現在の選択が 1 行以上交差するか。
  static func intersects(
    selection: DiffLineSelection?, bucket: DiffStageBucket, old: Range<Int>, new: Range<Int>,
    valid: ValidLines
  ) -> Bool {
    guard let selection, !selection.isEmpty, selection.bucket == bucket else { return false }
    let validOld = valid.validOld(old)
    let validNew = valid.validNew(new)
    return validOld.contains(where: { selection.oldLines.contains($0) })
      || validNew.contains(where: { selection.newLines.contains($0) })
  }
}
