import AppKit
import Metal
import simd

/// 置き場 1 つぶんの描画スレッドの持ち物——描画先・刻み・コマの記録・コマを描くかの覚え・点滅のタイマー・区画の列とその上端と
/// 高さ。置き場は面の並びの
/// もので、載っている面の持ち物は面ごとに在る（→ `SurfaceSlot`）。
final class PlaceSlot {
  let id: Int
  let scroll: ScrollBox
  /// 描画スレッドだけが変える位置と範囲（端への戻り・組んだ行で伸びた横の範囲）が変わったことを main へ知らせる
  /// （非同期）。
  let notify: @Sendable () -> Void
  var target: FrameTarget?
  var clock: FrameClock?
  let recorder = FrameRecorder()
  /// 置き場の箱。
  let box: PlaceBox
  /// 最後に描いたコマの置き場の材料の版と、描いた面。
  var drawnPlace = -1
  var drawnSurfaces: [Int] = []
  /// 出したコマのうち、まだ画面に出ていない（present も破棄もされていない）数。
  var unpresented = 0
  /// 上限で飛ばしたコマがある（画面に出たら次の刻みを待たずに描く）。
  var owed = false
  var idleTicks = 0
  /// 最後に描いたコマのスクロールの版と位置。
  var drawnScroll = -1
  var drawnPosition: SIMD2<Double>?
  /// 最後に描いたコマで、描画スレッドだけが進める動き（端への戻り・目的地へ送る動き）の途中だった。
  var advancing = false
  var drawnCaretVisible = false
  /// 字のアトラスか絵の差し込みの画像の地図が埋まって、字か画像を落としたコマを描いた（作り直してもう一度描く）。
  var atlasDirty = false
  /// 読んだ材料に入っていて、まだ描いていない打鍵の時刻。
  var keystrokes: [Double] = []
  /// 次に点滅が切り替わる時刻か、つまみが消え始める時刻の早い方に起きるタイマー（止めている間だけ）。
  var blinkTimer: CFRunLoopTimer?
  /// 面の並びが面の上に描くもの（→ `StackDecor`）と、並びが描く絵の画像の地図（初めて要るときに作る）。
  let decor = StackDecor()
  /// 面の並びのつまみの濃さの時間の動き。
  let motion = OverviewMotion()
  private var pictureResources: ZoneResources?
  /// 置き場の材料から引き取った区画の列と、そのうち面を持つ区画の番号と、区画の上端と高さ（→ `receive`・
  /// `Renderer.assemble`）。
  private(set) var sections: [PlaceSection] = []
  private(set) var surfaceIndices: Set<Int> = []
  var geometry: StackGeometry?

  init(id: Int, scroll: ScrollBox, box: PlaceBox, notify: @escaping @Sendable () -> Void) {
    self.id = id
    self.scroll = scroll
    self.box = box
    self.notify = notify
  }

  /// 置き場の材料 `material` から、まだ引き取っていない区画の列の変化を引き取り、持つ列へ当てる（置き場の鍵の中で）。面を
  /// 持たない区画の高さは、その場で上端と高さへ当てる（面を持つ区画の高さは、コマごとに面の材料から読んで当てる）。列を丸ごと
  /// 置き換えたら、上端と高さは次のコマで全部を測る。
  func receive(_ material: inout PlaceMaterial) {
    if let replaced = material.replacedSections.take() {
      sections = replaced
      surfaceIndices = Set(replaced.indices.filter { replaced[$0].holdsSurface })
      geometry = nil
    }
    for (index, section) in material.placedSections {
      sections[index] = section
      if section.holdsSurface {
        surfaceIndices.insert(index)
      } else {
        surfaceIndices.remove(index)
        geometry?.setHeight(section.height { _ in 0 }, of: index)
      }
    }
    material.placedSections.removeAll()
  }

  /// 並びが描く絵の画像の地図。
  func pictures(_ device: MTLDevice) -> ZoneResources {
    if let pictureResources { return pictureResources }
    let resources = ZoneResources(device: device)
    pictureResources = resources
    return resources
  }
}
