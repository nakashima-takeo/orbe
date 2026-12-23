import Foundation
import OrbeEditorCore

/// 差分の本文を右クリックした対象。行番号は新しい側の行（0 始まり）で、新しい側が無ければ nil。
struct DiffMenuTarget: Equatable {
  /// 部分操作の対象の区分と範囲。
  struct Change: Equatable {
    let bucket: DiffStageBucket
    let target: DiffStageAction.Target

    func action(_ operation: DiffStageAction.Operation) -> DiffStageAction {
      DiffStageAction(bucket: bucket, operation: operation, target: target)
    }
  }

  /// 押した行。
  let pressedLine: Int?
  /// 対象の行の、最初から最後まで。
  let lines: ClosedRange<Int>?
  /// 対象の行のテキストを改行で結んだもの。対象が本文の選択なら nil（面が ⌘C と同じくコピーする）。
  let text: String?
  /// 押した行が変更した行でなければ nil。
  let change: Change?

  /// 行差分 `hunks` の古い側の行 `line` に当たる新しい側の行。消えた行なら、その次に並ぶ新しい側の行。
  static func newLine(ofOld line: Int, _ hunks: [LineHunk]) -> Int {
    switch DiffRows.row(ofOld: line, hunks) {
    case .changed(let hunk, _): hunk.newLines.lowerBound
    case .context(let new): new
    }
  }
}

/// 差分が並べる本文の版。`middle` は 3 層差分の index の版。
private enum TextVersion {
  case old
  case middle
  case new
}

/// 版の本文の行。
private struct VersionLine {
  let version: TextVersion
  let line: Int
}

extension EditorDiff {
  /// 面 `surface` で押した所 `pressed` の対象（版の行の上でなければ nil）。
  ///
  /// コピーと行番号の対象は、行番号で選んだ行の中を押していれば選んだ行の全部、その外で文書の行を押していて本文の選択があれば
  /// その選択の行、どちらでもなければ押した行。部分操作の対象は、行番号で選んだ行の中なら選んだ行の全部、外なら押した行を
  /// 含むかたまり。
  func menuTarget(_ pressed: SurfaceMenuTarget.Body, on surface: any TextSurface)
    -> DiffMenuTarget?
  {
    guard content == .ready, let plan = appliedPlan, let row = pressed.pressedRow,
      let line = versionLine(of: row, on: surface)
    else { return nil }
    let stage = stageTarget(of: row, group: pressed.numberSelectGroup, on: surface)
    let selected = stage?.selected
    let lines: [VersionLine]
    let text: String?
    if selected == nil, case .document = row, pressed.selection.length > 0 {
      lines = [pressed.rows.lowerBound, pressed.rows.upperBound].map {
        VersionLine(version: line.version, line: $0)
      }
      text = nil
    } else {
      lines = selected ?? [line]
      text = self.text(of: lines)
    }
    // 行は並びの順で、新しい側の行への対応は単調なので、両端だけを変換する。
    let first = lines.first.flatMap { newLine(of: $0, in: plan) }
    let last = lines.last.flatMap { newLine(of: $0, in: plan) }
    return DiffMenuTarget(
      pressedLine: newLine(of: line, in: plan),
      lines: first.flatMap { first in last.map { first...max(first, $0) } }, text: text,
      change: stage?.change)
  }

  private func versionLine(of row: NumberSelectRow, on surface: any TextSurface) -> VersionLine? {
    switch row {
    case .document(let line):
      let version: TextVersion = surface === oldSurface ? .old : .new
      guard text(of: version) != nil else { return nil }
      return VersionLine(version: version, line: line)
    case .inserted(let source, let line):
      return VersionLine(version: presented == .inline && source == 0 ? .old : .middle, line: line)
    }
  }

  /// 押した行 `row` の部分操作の対象と、`row` を含む行番号の選択があればその選択の行。
  private func stageTarget(
    of row: NumberSelectRow, group: Int?, on surface: any TextSurface
  ) -> (change: DiffMenuTarget.Change, selected: [VersionLine]?)? {
    guard let group, let layout = numberSelectLayout(for: surface),
      let (bucket, target) = DiffStage.mapRow(row, group: group, in: layout)
    else { return nil }
    let blocks = DiffStage.blocks(for: bucket, in: layout)
    if let selection = currentLineSelection(), selection.key == id, selection.bucket == bucket,
      selection.contains(target)
    {
      return (
        DiffMenuTarget.Change(bucket: bucket, target: .lines(selection.patchSelection)),
        versionLines(of: selection, in: blocks, plan: layout.plan)
      )
    }
    return blocks.first { $0.contains(target) }.map {
      (DiffMenuTarget.Change(bucket: bucket, target: .hunk(old: $0.old, new: $0.new)), nil)
    }
  }

  /// 行番号で選んだ行を、かたまりごとに、消した行、足した行の順に並べた列。
  private func versionLines(
    of selection: DiffLineSelection, in blocks: [DiffStage.Block], plan: RowPlan
  ) -> [VersionLine] {
    let versions: (old: TextVersion, new: TextVersion) =
      switch (plan, selection.bucket) {
      case (.twoWay, _): (.old, .new)
      case (.layered, .staged): (.old, .middle)
      case (.layered, .unstaged): (.middle, .new)
      }
    return blocks.flatMap { block in
      block.old.filter(selection.oldLines.contains).map {
        VersionLine(version: versions.old, line: $0)
      }
        + block.new.filter(selection.newLines.contains).map {
          VersionLine(version: versions.new, line: $0)
        }
    }
  }

  private func newLine(of line: VersionLine, in plan: RowPlan) -> Int? {
    guard let new = currentNewRope else { return nil }
    let mapped: Int
    switch (line.version, plan) {
    case (.new, _):
      mapped = line.line
    case (_, .twoWay(let hunks, _)):
      mapped = DiffMenuTarget.newLine(ofOld: line.line, hunks)
    case (_, .layered(let segments, _)):
      if line.version == .old,
        let emptied = segments.first(where: { $0.index.isEmpty && $0.head.contains(line.line) })
      {
        // index で消えた行を index の境に対応づけると、同じ境に未ステージで足した行の後ろへずれる。
        mapped = emptied.worktree.lowerBound
      } else {
        let index =
          line.version == .old
          ? DiffMenuTarget.newLine(ofOld: line.line, DiffStage.hunks(for: .staged, in: segments))
          : line.line
        mapped = DiffMenuTarget.newLine(
          ofOld: index, DiffStage.hunks(for: .unstaged, in: segments))
      }
    }
    return min(mapped, new.lineCount - 1)
  }

  private func text(of lines: [VersionLine]) -> String {
    var ropes: [TextVersion: TextRope] = [:]
    return lines.compactMap { line -> String? in
      guard let rope = ropes[line.version] ?? text(of: line.version) else { return nil }
      ropes[line.version] = rope
      return rope.substring(rope.contentRange(ofRow: line.line))
    }.joined(separator: "\n")
  }

  /// 版の今の本文（その版に無ければ nil）。index の版の文書は、ステージ済みと未ステージの変更が重なるときだけ在る。
  private func text(of version: TextVersion) -> TextRope? {
    switch version {
    case .old: oldSide.isAbsent ? nil : old?.text
    case .middle: middle?.text ?? resolved.layeredIndex.map { TextRope($0) }
    case .new: currentNewRope
    }
  }
}
