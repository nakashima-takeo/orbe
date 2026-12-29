import AppKit
import OrbeEditorCore

extension MetalTextSurface {
  func settleRowBandHeights() {
    guard rows.hasRowBands else { return }
    var changed: [Int: Double] = [:]
    for (index, content) in rows.contents.enumerated() {
      guard case .rowBand(let band) = content else { continue }
      precondition(
        presentation.rowBands.indices.contains(band),
        "飾り帯の番号は表示の構成の rowBands の範囲に収める")
      let height = Double(max(0, presentation.rowBands[band].height))
      if height != rows.heights[index] { changed[index] = height }
    }
    guard !changed.isEmpty else { return }
    noteRowsChange()
    rows.setHeights(changed)
  }

  func paintRowBands() {
    transact {
      guard presentation.rowBands.contains(where: { $0.leading?.icon != nil }) else {
        guard !rowBandIcons.isEmpty else { return }
        rowBandIcons = []
        zoneImagesChanged = true
        write { $0.rowBandIcons = [] }
        return
      }
      let look = ZonePainter.Look(appearance: appearance, space: space, scale: scale)
      let icons: [ZonePixels?] = presentation.rowBands.map { band in
        guard let icon = band.leading?.icon else { return nil }
        return painter.pixels(icon.image, size: CGSize(width: icon.size, height: icon.size), look)
      }
      rowBandIcons = icons
      zoneImagesChanged = true
      write { $0.rowBandIcons = icons }
    }
  }
}
