import AppKit
import OrbeEditorCore

/// 帯のアイコンを外観・色空間・倍率で描いた材料（通常と、ポインタが乗った帯）。アイコンは帯の左上を原点に置く。
struct FoldBandIcons: Sendable {
  var normal: ZoneMaterial
  var hover: ZoneMaterial
}

/// 畳みの帯（→ `FoldBand`）——帯の高さは縦の並び（`RowLayout`）が持ち、地・線・アイコン・字は描画スレッドが見えている
/// 帯だけを描く。main が持つのは、ポインタの下の帯の畳み（ホバー）とアイコンの材料だけ。ホバーは並びとポインタから導く
/// 値で、並びを置き直せば捨て、同じ取引の確定の中でポインタを引き直して戻す（同じ帯の上にポインタが在る間、色が 1 コマも
/// 途切れない）。
extension MetalTextSurface {
  /// 表示の構成（`presentation`）の帯が変わった（取引の中）——帯の高さを並びに置き（見えている先頭の行は、取引の確定が
  /// 同じ位置に保つ）、帯が無くなればホバーを捨てる。
  func placeFoldBand() {
    noteRowsChange()
    rows.setBandHeight(Double(presentation.foldBand?.height ?? 0))
    if presentation.foldBand == nil { dropFoldBandHover() }
  }

  /// ホバーを、ポインタの下の帯の畳み `index`（無ければ nil）へ移す。変われば、自分とスクロールを共にする相手の面の材料に
  /// 書く（強調する帯は左右で 1 つ）。
  func hoverFoldBand(_ index: Int?) {
    guard index != foldBandHover else { return }
    foldBandHover = index
    publishFoldHover()
    partner?.publishFoldHover()
  }

  /// ホバーを捨てる（並びを置き直した・帯が無くなった）。
  func dropFoldBandHover() {
    hoverFoldBand(nil)
  }

  /// 強調する帯の畳み——自分のホバー、無ければスクロールを共にする相手の面のホバー（相手の面に同じ添字の畳みが無ければ
  /// 強調しない）——を材料に書く。
  func publishFoldHover() {
    let hover = (foldBandHover ?? partner?.foldBandHover).flatMap {
      $0 < rows.foldCount ? $0 : nil
    }
    write { $0.foldHover = hover }
  }

  /// 帯 `index` を押して、同じ帯の上で離した——畳みの受け手へ知らせる（同じ取引で、受け手が並びを置き直せる）。
  func pressFoldBand(_ index: Int) {
    transact { foldTarget?.surface(self, didPressFold: index) }
  }

  /// 帯のアイコンを外観・色空間・倍率で描き直して材料に書く（帯が字とアイコンを持たなければ外す）。
  func paintFoldBand() {
    let icons = presentation.foldBand.flatMap { band in
      band.label.map { label in
        let look = ZonePainter.Look(
          appearance: textView.effectiveAppearance, space: space, scale: scale)
        let frame = CGRect(
          x: label.leading, y: (band.height - label.imageSize) / 2, width: label.imageSize,
          height: label.imageSize)
        let paint = { (image: NSImage) in
          self.painter.paint(
            ZonePicture(
              height: band.height,
              layers: [
                (.zero, ZoneLayer(elements: [.image(ZoneImage(frame: frame, image: image))]))
              ]
            ), look, serial: { _ in 0 }
          ).material
        }
        return FoldBandIcons(normal: paint(label.image), hover: paint(label.hoverImage))
      }
    }
    foldBandIcons = icons
    write { $0.foldBandIcons = icons }
  }
}
