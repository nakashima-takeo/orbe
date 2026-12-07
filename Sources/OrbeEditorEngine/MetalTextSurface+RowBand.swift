import AppKit
import OrbeEditorCore

/// 行の境の飾り帯（→ `RowBand`）のアイコン画素と高さの更新。
extension MetalTextSurface {
  /// 表示の構成の `rowBands` が替わったとき（並び自体は置き直さない場合）、既存の飾り帯ブロックの番号を検査し、
  /// 高さが変わっていれば並びを組み直す。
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

  /// 飾り帯のアイコンを外観・色空間・倍率で描き直して材料に書く。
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
