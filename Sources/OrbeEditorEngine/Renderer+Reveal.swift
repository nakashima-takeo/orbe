import AppKit
import OrbeEditorCore

extension Renderer {
  func beginLines(_ slot: SurfaceSlot, _ material: FrameMaterial) {
    guard let content = material.content else { return }
    slot.lines.beginFrame(
      version: content.version, tabColumns: material.tabColumns,
      wrapWidth: material.rows.wrapping?.width, linkSchemes: material.arrangement.linkSchemes)
  }

  struct PendingReveal {
    let x: ClosedRange<Double>
    let lineWidth: Double
    let textWidth: Double
  }

  func pendingReveal(_ slot: SurfaceSlot, _ material: FrameMaterial) -> PendingReveal? {
    guard let content = material.content, material.rows.wrapping == nil else { return nil }
    guard let reveal = material.reveal, reveal.serial != slot.revealed else { return nil }
    slot.revealed = reveal.serial
    let text = content.text
    let location = min(max(0, reveal.range.location), text.length)
    let end = min(max(location, NSMaxRange(reveal.range)), text.length)
    let row = text.row(containing: location)
    let start = text.lineStart(row)
    let line = slot.lines.line(
      row: row, insertions: material.rows.insertedCharacters.insertions(into: row),
      source: { material.rows.source(row: row, in: text).source },
      tabColumns: material.tabColumns, config: slot.config, fonts: fonts, carets: true)
    guard let carets = line.carets else { return nil }
    let map = material.rows.map(ofLine: row)
    let isEmpty = end == location
    let x0 = Double(
      carets.x(at: map.shown(ofColumn: location - start, upstream: isEmpty && reveal.upstream)))
    let x1 =
      !isEmpty && text.row(containing: end) == row
      ? Double(carets.x(at: map.shown(ofColumn: end - start, upstream: true))) : x0
    let layout = slot.config.layout(
      size: material.size, lineCount: text.lineCount, rows: material.rows,
      arrangement: material.arrangement)
    return PendingReveal(
      x: min(x0, x1)...max(x0, x1), lineWidth: Double(line.width),
      textWidth: Double(layout.text.width))
  }
}
