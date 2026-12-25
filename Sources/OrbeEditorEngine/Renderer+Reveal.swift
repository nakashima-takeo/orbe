import AppKit
import OrbeEditorCore

/// 面の組版のキャッシュのコマの始まりと、取引が頼んだ横の「見えるところまで」の区間の解き方。
extension Renderer {
  /// 面の組版のキャッシュのコマを始める。
  func beginLines(_ slot: SurfaceSlot, _ material: FrameMaterial) {
    guard let content = material.content else { return }
    slot.lines.beginFrame(
      version: content.version, tabColumns: material.tabColumns,
      wrapWidth: material.rows.wrapping?.width, linkSchemes: material.arrangement.linkSchemes)
  }

  /// 横に見せる区間の、区間の x（本文の座標）・その行の幅・本文の列の幅。
  struct PendingReveal {
    let x: ClosedRange<Double>
    let lineWidth: Double
    let textWidth: Double
  }

  /// 取引が頼んだ横の「見えるところまで」がまだなら、済ませた印を付け、区間の行を組んで返す（組版のキャッシュのコマは
  /// 始めてあること）。区間の行はこのコマで描く行なので、組んだ結果はそのまま描くのに使う。折り返す面は横の範囲を持たない
  /// ので、横の位置を寄せない（nil）。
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
