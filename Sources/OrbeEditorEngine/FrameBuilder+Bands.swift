import Foundation
import OrbeEditorCore

/// 畳みの帯（→ `FoldBand`）と行の境の飾り帯（→ `RowBand`）——単一面（`!isPaired`）で見えている帯を、面の幅の層
/// （`wide`）へ描く。並列（`.pair`）では面自身の描画を抑え、`StackDecor` が左右の面と中央境を跨いで 1 本で描く。
extension FrameBuilder {
  func drawBands(_ source: Source, _ c: Context) {
    let g = c.g
    guard !c.arrangement.placing.isPaired, g.rows.hasBands,
      let band = c.arrangement.foldBand, let ink = c.palette.foldBand
    else { return }
    let bottom = g.scrollY + g.height - g.top
    let width = Double(source.material.size.width)
    let context = FoldBandPainter.Context(
      scale: g.scale, visibleY: g.top..<g.height, atlas: c.atlas, fonts: c.fonts,
      resources: source.zones)
    for index in g.rows.bands(from: g.scrollY, to: bottom, scale: g.scale)
    where g.rows.hasBand(index) {
      let topPx = g.top + g.rows.top(ofBand: index, scale: g.scale).rounded() - g.scrollY
      FoldBandPainter(
        spec: FoldBandPainter.Spec(
          band: band, ink: ink, icons: source.material.foldBandIcons,
          lineCount: g.rows.fold(index).count, hovered: source.material.foldHover == index),
        rect: FoldBandPainter.Rect(topPx: topPx, widthPt: width),
        context: context
      ).paint(into: &wide)
    }
  }

  /// 行の境の飾り帯（→ `RowBand`）——単一面（`!isPaired`）のときだけ見えている `.rowBand` ブロックを `wide` 層へ描く。
  func drawRowBands(_ source: Source, _ c: Context) {
    let g = c.g
    guard !c.arrangement.placing.isPaired, g.rows.hasRowBands, !c.arrangement.rowBands.isEmpty
    else { return }
    let bottom = g.scrollY + g.height - g.top
    let width = Double(source.material.size.width)
    let context = RowBandPainter.Context(
      scale: g.scale, visibleY: g.top..<g.height, atlas: c.atlas, fonts: c.fonts,
      resources: source.zones)
    for index in g.rows.blocks(from: g.scrollY, to: bottom, scale: g.scale) {
      guard case .rowBand(let bandIndex) = g.rows.contents[index],
        c.arrangement.rowBands.indices.contains(bandIndex),
        c.palette.rowBands.indices.contains(bandIndex)
      else { continue }
      let start = g.rows.top(ofBlock: index, scale: g.scale)
      let topPx = g.top + start.rounded() - g.scrollY
      let bottomPx = g.top + (start + g.rows.heights[index] * g.scale).rounded() - g.scrollY
      let icon =
        source.material.rowBandIcons.indices.contains(bandIndex)
        ? source.material.rowBandIcons[bandIndex] : nil
      RowBandPainter(
        spec: RowBandPainter.Spec(
          band: c.arrangement.rowBands[bandIndex], ink: c.palette.rowBands[bandIndex], icon: icon),
        rect: RowBandPainter.Rect(topPx: topPx, bottomPx: bottomPx, widthPt: width),
        context: context
      ).paint(into: &wide)
    }
  }

  /// 見えている畳み帯と飾り帯の縦区間（px・昇順）。単一面の操作ガター右罫線から差し引く。
  func visibleBandHoles(_ c: Context) -> [Range<Double>] {
    let g = c.g
    guard g.rows.hasBands || g.rows.hasRowBands else { return [] }
    let bottom = g.scrollY + g.height - g.top
    var holes: [Range<Double>] = []
    if g.rows.hasBands, let band = c.arrangement.foldBand, c.palette.foldBand != nil {
      let heightPx = Double(band.height) * g.scale
      for index in g.rows.bands(from: g.scrollY, to: bottom, scale: g.scale)
      where g.rows.hasBand(index) {
        let topPx = g.top + g.rows.top(ofBand: index, scale: g.scale).rounded() - g.scrollY
        let bottomPx = (topPx + heightPx).rounded()
        if bottomPx > g.top, topPx < g.height {
          holes.append(max(topPx, g.top)..<min(bottomPx, g.height))
        }
      }
    }
    if g.rows.hasRowBands, !c.arrangement.rowBands.isEmpty {
      for index in g.rows.blocks(from: g.scrollY, to: bottom, scale: g.scale) {
        guard case .rowBand(let bandIndex) = g.rows.contents[index],
          c.arrangement.rowBands.indices.contains(bandIndex),
          c.palette.rowBands.indices.contains(bandIndex)
        else { continue }
        let start = g.rows.top(ofBlock: index, scale: g.scale)
        let topPx = g.top + start.rounded() - g.scrollY
        let bottomPx = g.top + (start + g.rows.heights[index] * g.scale).rounded() - g.scrollY
        if bottomPx > g.top, topPx < g.height {
          holes.append(max(topPx, g.top)..<min(bottomPx, g.height))
        }
      }
    }
    return holes.sorted { $0.lowerBound < $1.lowerBound }
  }
}
