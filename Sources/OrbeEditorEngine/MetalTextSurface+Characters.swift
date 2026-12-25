import Foundation
import OrbeEditorCore

extension MetalTextSurface {
  func setCharacters(_ characters: SurfaceCharacters) {
    guard characters != self.characters else { return }
    placeCharacters(characters)
  }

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

  func trackCharacters(through batch: EditBatch, in before: TextRope) {
    guard !characters.document.isEmpty else { return }
    characters.track(through: batch.edits, in: before)
    let characters = characters
    write { $0.characters = characters }
  }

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
