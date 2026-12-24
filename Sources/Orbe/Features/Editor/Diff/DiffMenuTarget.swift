import Foundation
import OrbeEditorCore

/// 差分の本文を右クリックした対象。行番号は新しい側の行（0 始まり）で、新しい側が無ければ nil。
struct DiffMenuTarget: Equatable {
  /// 部分操作の対象の区分と範囲。
  struct Change: Equatable {
    let bucket: DiffStageBucket
    let target: DiffStageAction.Target
    /// 対象の行の数（両側とも入る対は 1 行）。
    let lineCount: Int

    func action(_ operation: DiffStageAction.Operation) -> DiffStageAction {
      DiffStageAction(bucket: bucket, operation: operation, target: target, lineCount: lineCount)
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

  /// 対の行を区間の外の行とみなす行差分 `hunks`（→ `LineCorrespondence.remainders`）の、古い側の行 `line` に当たる新しい側の行。
  /// 対の無い消えた行なら、その次に並ぶ新しい側の行。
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

/// 行番号で選んだ行。
private struct SelectedLines {
  /// コピーする行（並びの順。まとまった行は、新しい側の行 1 つ）。
  let copied: [VersionLine]
  /// 両側それぞれの、最初と最後の行。
  let ends: [VersionLine]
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
    guard content == .ready, let plan = applied?.plan, let row = pressed.pressedRow,
      let line = versionLine(of: row, on: surface, in: plan)
    else { return nil }
    let stage = stageTarget(of: row, group: pressed.numberSelectGroup, on: surface)
    let ends: [VersionLine]
    let text: String?
    if let selected = stage?.selected {
      ends = selected.ends
      text = self.text(of: selected.copied)
    } else if case .document = row, pressed.selection.length > 0 {
      ends = [pressed.rows.lowerBound, pressed.rows.upperBound].map {
        VersionLine(version: line.version, line: $0)
      }
      text = nil
    } else {
      ends = [line]
      text = self.text(of: [line])
    }
    // 新しい側の行への対応は、どちらの側でも単調なので、両端だけを変換する。
    let numbers = ends.compactMap { newLine(of: $0, in: plan) }
    return DiffMenuTarget(
      pressedLine: newLine(of: line, in: plan),
      lines: numbers.min().flatMap { first in numbers.max().map { first...$0 } }, text: text,
      change: stage?.change)
  }

  private func versionLine(
    of row: NumberSelectRow, on surface: any TextSurface, in plan: RowPlan
  ) -> VersionLine? {
    switch row {
    case .document(let line):
      let version: TextVersion = surface === oldSurface ? .old : .new
      guard text(of: version) != nil else { return nil }
      return VersionLine(version: version, line: line)
    case .inserted(let source, let line):
      guard presented == .inline, source == 0 else {
        return VersionLine(version: .middle, line: line)
      }
      // 重なりの上段のまとまった行は HEAD の行に描くが、ほかのまとまった行と同じく、新しい側（index）の行として扱う。
      if case .layered(let layers, _) = plan,
        let index = layers.staged.newLine(pairedWithOld: line)
      {
        return VersionLine(version: .middle, line: index)
      }
      return VersionLine(version: .old, line: line)
    }
  }

  /// 押した行 `row` の部分操作の対象と、`row` を含む行番号の選択があればその選択の行。
  private func stageTarget(
    of row: NumberSelectRow, group: Int?, on surface: any TextSurface
  ) -> (change: DiffMenuTarget.Change, selected: SelectedLines?)? {
    guard let group, let layout = numberSelectLayout(for: surface),
      let (bucket, target) = DiffStage.mapRow(row, group: group, in: layout)
    else { return nil }
    let blocks = DiffStage.blocks(for: bucket, in: layout)
    if let selection = currentLineSelection(), selection.key == id, selection.bucket == bucket,
      selection.contains(target)
    {
      return (
        DiffMenuTarget.Change(
          bucket: bucket, target: .lines(selection.patchSelection), lineCount: selection.count),
        selectedLines(selection, in: blocks, layout)
      )
    }
    return blocks.first { $0.contains(target) }.map {
      (
        DiffMenuTarget.Change(
          bucket: bucket, target: .hunk(old: $0.old, new: $0.new), lineCount: $0.lineCount), nil
      )
    }
  }

  /// 行番号で選んだ行。コピーする行の順は、インラインでは並びの順、並列ではかたまりごとに、消した行、足した行の順。
  private func selectedLines(
    _ selection: DiffLineSelection, in blocks: [DiffStage.Block], _ layout: DiffStage.Layout
  ) -> SelectedLines {
    let versions: (old: TextVersion, new: TextVersion) =
      switch (layout.plan, selection.bucket) {
      case (.twoWay, _): (.old, .new)
      case (.layered, .staged): (.old, .middle)
      case (.layered, .unstaged): (.middle, .new)
      }
    let old = { VersionLine(version: versions.old, line: $0) }
    let new = { VersionLine(version: versions.new, line: $0) }
    let copied =
      if layout.isSide {
        blocks.flatMap { block in
          block.old.filter(selection.oldLines.contains).map(old)
            + block.new.filter(selection.newLines.contains).map(new)
        }
      } else {
        DiffStage.selectableRows(for: selection.bucket, in: layout).filter(selection.contains)
          .compactMap { $0.new.map(new) ?? $0.old.map(old) }
      }
    let (oldLines, newLines) = (selection.oldLines, selection.newLines)
    return SelectedLines(
      copied: copied,
      ends: [oldLines.min(), oldLines.max()].compactMap { $0.map(old) }
        + [newLines.min(), newLines.max()].compactMap { $0.map(new) })
  }

  private func newLine(of line: VersionLine, in plan: RowPlan) -> Int? {
    guard let new = currentNewRope else { return nil }
    let mapped: Int
    switch (line.version, plan) {
    case (.new, _):
      mapped = line.line
    case (_, .twoWay(let lines, _)):
      mapped = DiffMenuTarget.newLine(ofOld: line.line, lines.remainders)
    case (_, .layered(let layers, _)):
      if line.version == .old,
        let emptied = layers.remainders.first(where: {
          $0.index.isEmpty && $0.head.contains(line.line)
        })
      {
        // index で消えた行を index の境に対応づけると、同じ境に未ステージで足した行の後ろへずれる。
        mapped = emptied.worktree.lowerBound
      } else {
        let index =
          line.version == .old
          ? DiffMenuTarget.newLine(ofOld: line.line, layers.staged.remainders) : line.line
        mapped = DiffMenuTarget.newLine(ofOld: index, layers.unstaged.remainders)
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
