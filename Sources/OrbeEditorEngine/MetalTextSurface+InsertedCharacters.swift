import Foundation
import OrbeEditorCore

/// 行の中へ差し込む字（→ `SurfaceRows.insertedCharacters`）を置く・変わった行だけを折り返し直す・契約を検査する。差し込む字は
/// 折り返しと行の高さを変えるので、縦の並び（`RowLayout`）が持つ。
extension MetalTextSurface {
  func setInsertedCharacters(_ characters: InsertedCharacters) {
    precondition(
      characters.isEmpty || !presentation.showsMinimap, "行の中への差し込みはミニマップを出していない面にだけ置く")
    let changes = characters.changes(from: rows.insertedCharacters.characters)
    guard !changes.isEmpty else { return }
    transact {
      placeInsertedCharacters(characters, changes, sources: inserted.map(\.content.text))
      rewrapInsertedCharacters(changes)
    }
  }

  /// 契約を検査し、前と違う行 `changes` か、今の並びと別のものに替わる出どころ `renewed` があれば置く（表示の構成を置いた後、並びを
  /// 置く前に呼ぶ）。`sources` は置く並びの出どころの本文。折り返しは `rewrapInsertedCharacters` で直す。
  func placeInsertedCharacters(
    _ characters: InsertedCharacters, _ changes: InsertedCharacters.Changes, sources: [TextRope],
    renewed: IndexSet = []
  ) {
    let text = bodySite.sourceContent?.text ?? TextRope("")
    do {
      try Self.validate(
        characters, lineCount: text.lineCount, sourceLines: sources.map(\.lineCount),
        styles: presentation.characterStyles.count)
    } catch {
      preconditionFailure(error.message)
    }
    guard !changes.isEmpty || !renewed.isEmpty else { return }
    noteRowsChange()
    rows.updateInsertedCharacters {
      $0.place(characters, changes, in: text, sources: sources, renewed: renewed)
      return true
    }
    for (source, lines) in changes.sources.enumerated() where source < inserted.count {
      inserted[source].wraps?.forget(lines)
    }
  }

  /// 差し込む字の変わった行 `changes` だけを折り返し直し、相手の面と高さを揃え直す行に加える（折り返さない面では何もしない）。
  func rewrapInsertedCharacters(_ changes: InsertedCharacters.Changes) {
    guard !changes.isEmpty, let wrapping = rows.wrapping,
      let text = bodySite.sourceContent?.text, wrapping.lines.lineCount == text.lineCount
    else { return }
    let characters = rows.insertedCharacters
    let metrics = wrapMetrics(width: wrapping.width, tabWidth: wrapping.tabWidth)
    let lines = IndexSet(changes.document).rangeView.map {
      (lines: $0, with: characters.wrap($0, in: text, metrics))
    }
    let inserted = changedInsertedWraps(changes, wrapping)
    guard !lines.isEmpty || !inserted.isEmpty else { return }
    rows.replaceWraps(lines: lines, inserted: inserted)
    guard partner != nil else { return }
    let items =
      lines.map {
        rows.itemIndex(ofLine: $0.lines.lowerBound)..<rows.itemIndex(ofLine: $0.lines.upperBound)
      }
      + inserted.map {
        rows.itemIndex(ofInserted: $0.lines.lowerBound)..<rows.itemIndex(
          ofInserted: $0.lines.upperBound - 1) + 1
      }
    for range in items { transaction?.unpaired.note(range, count: rows.itemCount) }
  }

  /// 差し込む字の変わった出どころの行を指す、差し込んだ行（塊をまたいで上から数えた番号の区間ごと）の折り返し。
  private func changedInsertedWraps(
    _ changes: InsertedCharacters.Changes, _ wrapping: RowLayout.Wrapping
  ) -> [(lines: Range<Int>, with: [WrappedLine?])] {
    let changed = changes.sources.map { IndexSet($0) }
    guard changed.contains(where: { !$0.isEmpty }) else { return [] }
    let refs = rows.insertedSources
    let indices = IndexSet(
      refs.indices.filter { index in
        refs[index].map {
          changed.indices.contains($0.source) && changed[$0.source].contains($0.line)
        }
          ?? false
      })
    var wraps = insertedWraps(
      indices.map { refs[$0] }, width: wrapping.width, tabWidth: wrapping.tabWidth)[...]
    return indices.rangeView.map { range in
      defer { wraps = wraps.dropFirst(range.count) }
      return (range, Array(wraps.prefix(range.count)))
    }
  }

  /// 行の中へ差し込む字の契約の検査。`lineCount` は置く時点の文書の写しの行数、`sourceLines` は出どころの写しの行数、`styles`
  /// は表示の構成の字の範囲の見え方の数。
  static func validate(
    _ characters: InsertedCharacters, lineCount: Int, sourceLines: [Int], styles: Int
  ) throws(RowsViolation) {
    guard characters.sources.count <= sourceLines.count else { throw .insertedCharacterRows }
    for (rows, lines) in zip([characters.document] + characters.sources, [lineCount] + sourceLines)
    {
      let spans = rows.spans
      var next = 0
      for entry in rows.entries {
        let row = entry.row
        guard (next..<max(next, lines)).contains(row.line) else { throw .insertedCharacterRows }
        next = row.line + 1
        guard sourceLines.indices.contains(row.source),
          (0..<sourceLines[row.source]).contains(row.sourceLine)
        else { throw .insertedCharacterSources }
        var (start, end, text) = (-1, 0, 0)
        for span in spans[entry.spans] {
          guard start < span.columns.lowerBound, end <= span.columns.lowerBound,
            text <= span.text.lowerBound
          else { throw .insertedCharacterColumns }
          guard (0..<styles).contains(span.style) else { throw .insertedCharacterStyles }
          (start, end) = (span.columns.lowerBound, span.columns.upperBound)
          text = span.text.upperBound
        }
      }
    }
  }
}
