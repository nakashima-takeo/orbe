import Foundation
import OrbeEditorCore

/// `DiffStage` の座標写像・区分のかたまりの列・表示順選択可能行リスト・行選択イベント更新の純関数群。
extension DiffStage {
  /// 表示行（`NumberSelectRow`）と `group` を、対象区分と版行番号へ写像する。
  static func mapRow(_ row: NumberSelectRow, group: Int, in layout: Layout)
    -> (bucket: DiffStageBucket, target: DiffLineSelection.SelectableRow)?
  {
    guard let bucket = DiffStageBucket(rawValue: group),
      let row = mapSingleRow(row, bucket: bucket, in: layout)
    else { return nil }
    guard !layout.isSide else { return (bucket, row) }
    return row.joined(in: layout.lines(for: bucket)).valid(in: layout.valid(for: bucket))
      .map { (bucket, $0) }
  }

  /// 表示行を、区分 `bucket` の片側の版行番号へ写像する。
  private static func mapSingleRow(
    _ row: NumberSelectRow, bucket: DiffStageBucket, in layout: Layout
  ) -> DiffLineSelection.SelectableRow? {
    switch (layout.mode, layout.plan) {
    case (.twoWay(let planBucket, let valid), .twoWay(let lines, _)):
      guard bucket == planBucket else { return nil }
      return mapTwoWay(row, hunks: lines.hunks, valid: valid, layout: layout)
    case (.layered(let stagedValid, let unstagedValid), .layered(let layers, _)):
      let valid = bucket == .staged ? stagedValid : unstagedValid
      return mapLayered(
        row, bucket: bucket, segments: layers.segments, valid: valid, layout: layout)
    default:
      return nil
    }
  }

  /// 変更のかたまり 1 つの、操作できる行の範囲（ガターのボタンの対象と同じ）。
  struct Block: Equatable {
    let old: Range<Int>
    let new: Range<Int>
    /// 行の数（両側とも入る対は 1 行）。
    let lineCount: Int

    /// 変更区間 `hunk` のうち、有効行範囲 `valid` に入る行。`lines` は、区分の行の対応。
    init(_ hunk: LineHunk, valid: ValidLines, in lines: LineCorrespondence) {
      old = valid.validOld(hunk.oldLines)
      new = valid.validNew(hunk.newLines)
      lineCount = old.count + new.count - lines.pairCount(in: LineHunk(old: old, new: new))
    }

    /// `row` の行を（対なら両側とも）含むか。
    func contains(_ row: DiffLineSelection.SelectableRow) -> Bool {
      (row.old.map(old.contains) ?? true) && (row.new.map(new.contains) ?? true)
    }
  }

  /// 区分 `bucket` のかたまりを上から並べた列を返す。
  static func blocks(for bucket: DiffStageBucket, in layout: Layout) -> [Block] {
    let lines = layout.lines(for: bucket)
    let valid = layout.valid(for: bucket)
    let hunks =
      if case (.layered, .layered(let layers, _)) = (layout.mode, layout.plan) {
        Self.hunks(for: bucket, in: layers.segments)
      } else {
        lines.hunks
      }
    return hunks.map { Block($0, valid: valid, in: lines) }
  }

  /// 3 層の区間の列から、区分 `bucket` の行差分（`staged`: HEAD → index、`unstaged`: index → 作業ツリー）を取り出す。
  static func hunks(for bucket: DiffStageBucket, in segments: [DiffLayers.Segment]) -> [LineHunk] {
    segments.flatMap { segment -> [LineHunk] in
      switch (bucket, segment.kind) {
      case (.staged, .staged): [LineHunk(old: segment.head, new: segment.index)]
      case (.unstaged, .unstaged): [LineHunk(old: segment.index, new: segment.worktree)]
      case (.staged, .overlap(let staged, _)): staged
      case (.unstaged, .overlap(_, let unstaged)): unstaged
      default: []
      }
    }
  }

  /// 同一区分の選択可能な全変更行を表示順に並べた列を返す。インラインの順は `LineCorrespondence.blocks(in:)`。
  /// 並列の範囲選択・ドラッグ選択では押した面だけを対象にするため `sideFilter` で片側へ絞る。
  static func selectableRows(
    for bucket: DiffStageBucket, in layout: Layout, sideFilter: DiffLineSide? = nil
  ) -> [DiffLineSelection.SelectableRow] {
    let lines = layout.lines(for: bucket)
    let valid = layout.valid(for: bucket)
    var rows: [DiffLineSelection.SelectableRow?] = []
    for hunk in lines.hunks {
      if layout.isSide {
        appendSideRows(of: hunk, sideFilter: sideFilter, to: &rows)
        continue
      }
      for block in lines.blocks(in: hunk) {
        switch block {
        case .pairs(let old, let new):
          rows += zip(old, new).map { .pair(old: $0, new: $1) }
        case .remainder(let rest):
          rows += rest.oldLines.map { .old($0) }
          rows += rest.newLines.map { .new($0) }
        }
      }
    }
    return rows.compactMap { $0?.valid(in: valid) }
  }

  private static func appendSideRows(
    of hunk: LineHunk, sideFilter: DiffLineSide?,
    to rows: inout [DiffLineSelection.SelectableRow?]
  ) {
    let (old, new) = (hunk.oldLines, hunk.newLines)
    for k in 0..<max(old.count, new.count) {
      if sideFilter != .new, k < old.count { rows.append(.old(old.lowerBound + k)) }
      if sideFilter != .old, k < new.count { rows.append(.new(new.lowerBound + k)) }
    }
  }

  /// 行番号選択イベントを現在の選択状態へ適用した次の選択状態を返す。
  static func applyEvent(
    _ event: NumberSelectEvent, to current: DiffLineSelection?, key: EditorDiff.Key,
    in layout: Layout
  ) -> DiffLineSelection? {
    switch event {
    case .toggle(let row, let group):
      guard let mapped = mapRow(row, group: group, in: layout) else { return current }
      let lines = layout.lines(for: mapped.bucket)
      var next = baseSelection(current, key: key, bucket: mapped.bucket)
      if next.contains(mapped.target) {
        next.remove([mapped.target], in: lines)
      } else {
        next.insert([mapped.target], in: lines)
      }
      next.anchor = mapped.target
      return next.isEmpty ? nil : next

    case .extend(let row, let group):
      guard let mapped = mapRow(row, group: group, in: layout) else { return current }
      return applyExtend(
        mapped.target, bucket: mapped.bucket, current: current, key: key, in: layout)

    case .drag(let from, let to, let group, let selecting):
      guard
        let start = mapRow(from, group: group, in: layout),
        let end = mapRow(to, group: group, in: layout),
        start.bucket == end.bucket
      else { return current }
      let ordered = selectableRows(for: start.bucket, in: layout, sideFilter: layout.sideFilter)
      guard let i = ordered.firstIndex(of: start.target),
        let j = ordered.firstIndex(of: end.target)
      else { return current }
      let (lines, rows) = (layout.lines(for: start.bucket), ordered[min(i, j)...max(i, j)])
      var next = baseSelection(current, key: key, bucket: start.bucket)
      if selecting { next.insert(rows, in: lines) } else { next.remove(rows, in: lines) }
      next.anchor = end.target
      return next.isEmpty ? nil : next
    }
  }

  private static func applyExtend(
    _ target: DiffLineSelection.SelectableRow, bucket: DiffStageBucket,
    current: DiffLineSelection?, key: EditorDiff.Key, in layout: Layout
  ) -> DiffLineSelection? {
    let lines = layout.lines(for: bucket)
    var next = baseSelection(current, key: key, bucket: bucket)
    let ordered = selectableRows(for: bucket, in: layout, sideFilter: layout.sideFilter)
    // 並列の列は片側の行だけなので、インラインで選んだ対の起点は、押した面の側の行で探す。
    if let anchor = next.anchor?.part(layout.sideFilter), let i = ordered.firstIndex(of: anchor),
      let j = ordered.firstIndex(of: target)
    {
      next.insert(ordered[min(i, j)...max(i, j)], in: lines)
    } else {
      next.insert([target], in: lines)
      next.anchor = target
    }
    return next.isEmpty ? nil : next
  }

  private static func baseSelection(
    _ current: DiffLineSelection?, key: EditorDiff.Key, bucket: DiffStageBucket
  ) -> DiffLineSelection {
    if let current, current.key == key, current.bucket == bucket { return current }
    return DiffLineSelection(key: key, bucket: bucket, in: LineCorrespondence())
  }

  // MARK: - 2 層・3 層写像

  private static func mapTwoWay(
    _ row: NumberSelectRow, hunks: [LineHunk], valid: ValidLines, layout: Layout
  ) -> DiffLineSelection.SelectableRow? {
    if layout.isSide {
      guard case .document(let line) = row else { return nil }
      if layout.isLeft {
        guard valid.isValidOld(line), hunks.contains(where: { $0.oldLines.contains(line) }) else {
          return nil
        }
        return .old(line)
      }
      guard valid.isValidNew(line), hunks.contains(where: { $0.newLines.contains(line) }) else {
        return nil
      }
      return .new(line)
    }
    switch row {
    case .inserted(source: 0, line: let line):
      guard valid.isValidOld(line), hunks.contains(where: { $0.oldLines.contains(line) }) else {
        return nil
      }
      return .old(line)
    case .document(let line):
      guard valid.isValidNew(line), hunks.contains(where: { $0.newLines.contains(line) }) else {
        return nil
      }
      return .new(line)
    default:
      return nil
    }
  }

  private static func mapLayered(
    _ row: NumberSelectRow, bucket: DiffStageBucket, segments: [DiffLayers.Segment],
    valid: ValidLines, layout: Layout
  ) -> DiffLineSelection.SelectableRow? {
    if layout.isSide {
      return layout.isLeft
        ? mapLayeredSideLeft(row, bucket: bucket, segments: segments, valid: valid)
        : mapLayeredSideRight(row, bucket: bucket, segments: segments, valid: valid)
    }
    return mapLayeredInline(row, bucket: bucket, segments: segments, valid: valid)
  }

  private static func mapLayeredInline(
    _ row: NumberSelectRow, bucket: DiffStageBucket, segments: [DiffLayers.Segment],
    valid: ValidLines
  ) -> DiffLineSelection.SelectableRow? {
    switch row {
    case .inserted(source: 0, line: let headLine):
      return mapHeadLine(headLine, bucket: bucket, segments: segments, valid: valid)
    case .inserted(source: 1, line: let indexLine):
      return mapOverlapIndex(indexLine, bucket: bucket, segments: segments, valid: valid)
    case .document(let worktreeLine):
      return mapWorktreeLine(worktreeLine, bucket: bucket, segments: segments, valid: valid)
    default:
      return nil
    }
  }

  private static func mapLayeredSideLeft(
    _ row: NumberSelectRow, bucket: DiffStageBucket, segments: [DiffLayers.Segment],
    valid: ValidLines
  ) -> DiffLineSelection.SelectableRow? {
    switch row {
    case .document(let headLine):
      return mapHeadLine(headLine, bucket: bucket, segments: segments, valid: valid)
    case .inserted(source: 0, line: let indexLine):
      guard bucket == .unstaged else { return nil }
      return mapOverlapIndex(indexLine, bucket: .unstaged, segments: segments, valid: valid)
    default:
      return nil
    }
  }

  private static func mapLayeredSideRight(
    _ row: NumberSelectRow, bucket: DiffStageBucket, segments: [DiffLayers.Segment],
    valid: ValidLines
  ) -> DiffLineSelection.SelectableRow? {
    switch row {
    case .inserted(source: 0, line: let indexLine):
      guard bucket == .staged else { return nil }
      return mapOverlapIndex(indexLine, bucket: .staged, segments: segments, valid: valid)
    case .document(let worktreeLine):
      return mapWorktreeLine(worktreeLine, bucket: bucket, segments: segments, valid: valid)
    default:
      return nil
    }
  }

  private static func mapHeadLine(
    _ line: Int, bucket: DiffStageBucket, segments: [DiffLayers.Segment], valid: ValidLines
  ) -> DiffLineSelection.SelectableRow? {
    for seg in segments where seg.head.contains(line) {
      switch (bucket, seg.kind) {
      case (.staged, .staged):
        return valid.isValidOld(line) ? .old(line) : nil
      case (.staged, .overlap(let sHunks, _)):
        guard sHunks.contains(where: { $0.oldLines.contains(line) }), valid.isValidOld(line) else {
          return nil
        }
        return .old(line)
      case (.unstaged, .unstaged):
        let indexLine = seg.index.lowerBound + (line - seg.head.lowerBound)
        return valid.isValidOld(indexLine) ? .old(indexLine) : nil
      default:
        continue
      }
    }
    return nil
  }

  private static func mapWorktreeLine(
    _ line: Int, bucket: DiffStageBucket, segments: [DiffLayers.Segment], valid: ValidLines
  ) -> DiffLineSelection.SelectableRow? {
    for seg in segments where seg.worktree.contains(line) {
      switch (bucket, seg.kind) {
      case (.staged, .staged):
        let indexLine = seg.index.lowerBound + (line - seg.worktree.lowerBound)
        return valid.isValidNew(indexLine) ? .new(indexLine) : nil
      case (.unstaged, .unstaged):
        return valid.isValidNew(line) ? .new(line) : nil
      case (.unstaged, .overlap(_, let uHunks)):
        guard uHunks.contains(where: { $0.newLines.contains(line) }), valid.isValidNew(line) else {
          return nil
        }
        return .new(line)
      default:
        continue
      }
    }
    return nil
  }

  private static func mapOverlapIndex(
    _ line: Int, bucket: DiffStageBucket, segments: [DiffLayers.Segment], valid: ValidLines
  ) -> DiffLineSelection.SelectableRow? {
    for seg in segments where seg.index.contains(line) {
      guard case .overlap(let sHunks, let uHunks) = seg.kind else { continue }
      switch bucket {
      case .staged:
        guard sHunks.contains(where: { $0.newLines.contains(line) }), valid.isValidNew(line) else {
          return nil
        }
        return .new(line)
      case .unstaged:
        guard uHunks.contains(where: { $0.oldLines.contains(line) }), valid.isValidOld(line) else {
          return nil
        }
        return .old(line)
      }
    }
    return nil
  }
}

extension EditorDiff.RowPlan {
  /// 区分 `bucket` の行の対応（区分の版行番号）。
  func lines(for bucket: DiffStageBucket) -> LineCorrespondence {
    switch self {
    case .twoWay(let lines, _): lines
    case .layered(let layers, _): bucket == .staged ? layers.staged : layers.unstaged
    }
  }
}

private extension DiffStage.Layout {
  /// 選ぶ行を決める行の対応（区分の版行番号）。
  func lines(for bucket: DiffStageBucket) -> LineCorrespondence {
    switch (mode, plan) {
    case (.twoWay(let own, _), .twoWay(let lines, _)):
      return own == bucket ? lines : LineCorrespondence()
    case (.layered, .layered): return plan.lines(for: bucket)
    default: return LineCorrespondence()
    }
  }

  /// 区分 `bucket` の有効行範囲。
  func valid(for bucket: DiffStageBucket) -> DiffStage.ValidLines {
    switch mode {
    case .twoWay(_, let valid): valid
    case .layered(let staged, let unstaged): bucket == .staged ? staged : unstaged
    }
  }

  /// 並列表示では押した側の面だけを対象にし、インライン表示では両側を含める。
  var sideFilter: DiffLineSide? {
    isSide ? (isLeft ? .old : .new) : nil
  }
}
