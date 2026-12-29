import AppKit
import OrbeEditorCore

struct FoldBandIcons: Sendable {
  var normal: ZonePixels?
  var hover: ZonePixels?
}

extension MetalTextSurface {
  func placeFoldBand() {
    noteRowsChange()
    rows.setBandHeight(Double(presentation.foldBand?.height ?? 0))
    if presentation.foldBand == nil { dropFoldBandHover() }
  }

  func hoverFoldBand(_ index: Int?) {
    guard index != foldBandHover else { return }
    foldBandHover = index
    publishFoldHover()
    partner?.publishFoldHover()
  }

  func dropFoldBandHover() {
    hoverFoldBand(nil)
  }

  func publishFoldHover() {
    let hover = (foldBandHover ?? partner?.foldBandHover).flatMap {
      $0 < rows.foldCount ? $0 : nil
    }
    write { $0.foldHover = hover }
  }

  func pressFoldBand(_ index: Int) {
    transact { foldTarget?.surface(self, didPressFold: index) }
  }

  func paintFoldBand() {
    transact {
      let icons = presentation.foldBand.flatMap { band in
        band.label.map { label in
          let look = ZonePainter.Look(appearance: appearance, space: space, scale: scale)
          let size = CGSize(width: label.imageSize, height: label.imageSize)
          return FoldBandIcons(
            normal: painter.pixels(label.image, size: size, look),
            hover: painter.pixels(label.hoverImage, size: size, look))
        }
      }
      foldBandIcons = icons
      zoneImagesChanged = true
      write { $0.foldBandIcons = icons }
    }
  }
}
