import Foundation
import OrbeEditorCore

/// 見え方を替える字の範囲（→ `SurfaceRows.characters`）を置く・面自身の編集でずらす・契約を検査する。縦の並び（`RowLayout`）
/// とは別に持つ——範囲が変わっても、並びの版・折り返し・高さは変わらない。
extension MetalTextSurface {
  func setCharacters(_ characters: SurfaceCharacters) {
    guard characters != self.characters else { return }
    placeCharacters(characters)
  }

  /// 契約を検査して置く（並びと表示の構成を置いた後に呼ぶ）。
  func placeCharacters(_ characters: SurfaceCharacters) {
    do {
      try Self.validate(
        characters, lineCount: bodySite.sourceContent?.text.lineCount ?? 1,
        sourceLines: inserted.map(\.content.text.lineCount),
        styles: presentation.characterStyles.count)
    } catch {
      preconditionFailure(error.message)
    }
    self.characters = characters
    write { $0.characters = characters }
  }

  /// 面自身の編集の束 `batch`（束の前の本文が `before`）で、文書の行の範囲をずらす。
  func trackCharacters(through batch: EditBatch, in before: TextRope) {
    guard !characters.document.isEmpty else { return }
    characters.track(through: batch.edits, in: before)
    let characters = characters
    write { $0.characters = characters }
  }

  /// 字の範囲の契約の検査。`lineCount` は置く時点の文書の写しの行数、`sourceLines` は出どころの写しの行数、`styles` は
  /// 表示の構成の字の範囲の見え方の数。
  static func validate(
    _ characters: SurfaceCharacters, lineCount: Int, sourceLines: [Int], styles: Int
  ) throws(RowsViolation) {
    guard characters.sources.count <= sourceLines.count else { throw .characterRows }
    for (rows, lines) in zip([characters.document] + characters.sources, [lineCount] + sourceLines)
    {
      let spans = rows.spans
      var next = 0
      for entry in rows.entries {
        guard (next..<max(next, lines)).contains(entry.row.line) else { throw .characterRows }
        next = entry.row.line + 1
        var end = 0
        for span in spans[entry.spans] {
          guard end <= span.columns.lowerBound else { throw .characterColumns }
          guard (0..<styles).contains(span.style) else { throw .characterStyles }
          end = span.columns.upperBound
        }
      }
    }
  }
}
