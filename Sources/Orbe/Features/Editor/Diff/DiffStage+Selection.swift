import Foundation
import OrbeEditorCore

/// `DiffStage` の座標写像・表示順選択可能行リスト・行選択イベント更新の純関数群。
extension DiffStage {
  /// 表示行（`NumberSelectRow`）と `group` を、対象区分と版行番号へ写像する。
  static func mapRow(_ row: NumberSelectRow, group: Int, in layout: Layout)
    -> (bucket: DiffStageBucket, target: DiffLineSelection.SelectableRow)?
  {
    guard let bucket = DiffStageBucket(rawValue: group) else { return nil }
    switch (layout.mode, layout.plan) {
    case (.twoWay(let planBucket, let valid), .twoWay(let lines, _)):
      guard bucket == planBucket else { return nil }
      return mapTwoWay(row, hunks: lines.hunks, valid: valid, layout: layout).map { (bucket, $0) }
    case (.layered(let stagedValid, let unstagedValid), .layered(let layers, _)):
      let valid = bucket == .staged ? stagedValid : unstagedValid
      return mapLayered(
        row, bucket: bucket, segments: layers.segments, valid: valid, layout: layout
      )
      .map { (bucket, $0) }
    default:
      return nil
    }
  }

  /// 同一区分の選択可能な全変更行を表示順に並べた列を返す。
  /// 並列の範囲選択・ドラッグ選択では押した面だけを対象にするため `sideFilter` で片側へ絞る。
  static func selectableRows(
    for bucket: DiffStageBucket, in layout: Layout, sideFilter: DiffLineSide? = nil
  ) -> [DiffLineSelection.SelectableRow] {
    switch (layout.mode, layout.plan) {
    case (.twoWay(let planBucket, let valid), .twoWay(let lines, _)):
      guard bucket == planBucket else { return [] }
      var rows: [DiffLineSelection.SelectableRow] = []
      for hunk in lines.hunks {
        appendRows(
          old: hunk.oldLines, new: hunk.newLines, valid: valid,
          order: RowOrder(isSide: layout.isSide, sideFilter: sideFilter), to: &rows)
      }
      return rows
    case (.layered(let stagedValid, let unstagedValid), .layered(let layers, _)):
      let valid = bucket == .staged ? stagedValid : unstagedValid
      return layeredSelectableRows(
        for: bucket, segments: layers.segments, valid: valid,
        order: RowOrder(isSide: layout.isSide, sideFilter: sideFilter))
    default:
      return []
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
      var next = baseSelection(current, key: key, bucket: mapped.bucket)
      if next.contains(mapped.target) {
        next.remove(mapped.target)
      } else {
        next.insert(mapped.target)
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
      var next = baseSelection(current, key: key, bucket: start.bucket)
      for item in ordered[min(i, j)...max(i, j)] {
        if selecting { next.insert(item) } else { next.remove(item) }
      }
      next.anchor = end.target
      return next.isEmpty ? nil : next
    }
  }

  private struct RowOrder {
    let isSide: Bool
    let sideFilter: DiffLineSide?
  }

  private static func applyExtend(
    _ target: DiffLineSelection.SelectableRow, bucket: DiffStageBucket,
    current: DiffLineSelection?, key: EditorDiff.Key, in layout: Layout
  ) -> DiffLineSelection? {
    var next = baseSelection(current, key: key, bucket: bucket)
    let ordered = selectableRows(for: bucket, in: layout, sideFilter: layout.sideFilter)
    if let anchor = next.anchor, let i = ordered.firstIndex(of: anchor),
      let j = ordered.firstIndex(of: target)
    {
      for item in ordered[min(i, j)...max(i, j)] { next.insert(item) }
    } else {
      next.insert(target)
      next.anchor = target
    }
    return next.isEmpty ? nil : next
  }

  private static func baseSelection(
    _ current: DiffLineSelection?, key: EditorDiff.Key, bucket: DiffStageBucket
  ) -> DiffLineSelection {
    if let current, current.key == key, current.bucket == bucket { return current }
    return DiffLineSelection(key: key, bucket: bucket, oldLines: [], newLines: [], anchor: nil)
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
        return .init(side: .old, line: line)
      }
      guard valid.isValidNew(line), hunks.contains(where: { $0.newLines.contains(line) }) else {
        return nil
      }
      return .init(side: .new, line: line)
    }
    switch row {
    case .inserted(source: 0, line: let line):
      guard valid.isValidOld(line), hunks.contains(where: { $0.oldLines.contains(line) }) else {
        return nil
      }
      return .init(side: .old, line: line)
    case .document(let line):
      guard valid.isValidNew(line), hunks.contains(where: { $0.newLines.contains(line) }) else {
        return nil
      }
      return .init(side: .new, line: line)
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
        return valid.isValidOld(line) ? .init(side: .old, line: line) : nil
      case (.staged, .overlap(let sHunks, _)):
        guard sHunks.contains(where: { $0.oldLines.contains(line) }), valid.isValidOld(line) else {
          return nil
        }
        return .init(side: .old, line: line)
      case (.unstaged, .unstaged):
        let indexLine = seg.index.lowerBound + (line - seg.head.lowerBound)
        return valid.isValidOld(indexLine) ? .init(side: .old, line: indexLine) : nil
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
        return valid.isValidNew(indexLine) ? .init(side: .new, line: indexLine) : nil
      case (.unstaged, .unstaged):
        return valid.isValidNew(line) ? .init(side: .new, line: line) : nil
      case (.unstaged, .overlap(_, let uHunks)):
        guard uHunks.contains(where: { $0.newLines.contains(line) }), valid.isValidNew(line) else {
          return nil
        }
        return .init(side: .new, line: line)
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
        return .init(side: .new, line: line)
      case .unstaged:
        guard uHunks.contains(where: { $0.oldLines.contains(line) }), valid.isValidOld(line) else {
          return nil
        }
        return .init(side: .old, line: line)
      }
    }
    return nil
  }

  // MARK: - 表示順選択可能行リスト

  private static func layeredSelectableRows(
    for bucket: DiffStageBucket, segments: [DiffLayers.Segment], valid: ValidLines,
    order: RowOrder
  ) -> [DiffLineSelection.SelectableRow] {
    var rows: [DiffLineSelection.SelectableRow] = []
    for seg in segments {
      switch (bucket, seg.kind) {
      case (.staged, .staged):
        appendRows(old: seg.head, new: seg.index, valid: valid, order: order, to: &rows)
      case (.unstaged, .unstaged):
        appendRows(old: seg.index, new: seg.worktree, valid: valid, order: order, to: &rows)
      case (.staged, .overlap(let sHunks, _)):
        for hunk in sHunks {
          appendRows(old: hunk.oldLines, new: hunk.newLines, valid: valid, order: order, to: &rows)
        }
      case (.unstaged, .overlap(_, let uHunks)):
        for hunk in uHunks {
          appendRows(old: hunk.oldLines, new: hunk.newLines, valid: valid, order: order, to: &rows)
        }
      default:
        break
      }
    }
    return rows
  }

  private static func appendRows(
    old: Range<Int>, new: Range<Int>, valid: ValidLines, order: RowOrder,
    to rows: inout [DiffLineSelection.SelectableRow]
  ) {
    let validOld = valid.validOld(old)
    let validNew = valid.validNew(new)
    if order.isSide {
      let count = max(validOld.count, validNew.count)
      for k in 0..<count {
        if order.sideFilter != .new, k < validOld.count {
          rows.append(.init(side: .old, line: validOld.lowerBound + k))
        }
        if order.sideFilter != .old, k < validNew.count {
          rows.append(.init(side: .new, line: validNew.lowerBound + k))
        }
      }
    } else {
      if order.sideFilter != .new {
        for line in validOld { rows.append(.init(side: .old, line: line)) }
      }
      if order.sideFilter != .old {
        for line in validNew { rows.append(.init(side: .new, line: line)) }
      }
    }
  }
}

private extension DiffStage.Layout {
  /// 並列表示では押した側の面だけを対象にし、インライン表示では両側を含める。
  var sideFilter: DiffLineSide? {
    isSide ? (isLeft ? .old : .new) : nil
  }
}
