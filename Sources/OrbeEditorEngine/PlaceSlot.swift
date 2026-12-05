import AppKit
import Metal
import simd

/// 置き場 1 つぶんの描画スレッドの持ち物——描画先・刻み・コマの記録・コマを描くかの覚え・点滅のタイマーと、載っている面の
/// 持ち物（→ `SurfaceSlot`）。
final class PlaceSlot {
  let id: Int
  let scroll: ScrollBox
  /// 描画スレッドだけが変える位置と範囲（端への戻り・組んだ行で伸びた横の範囲）が変わったことを main へ知らせる
  /// （非同期）。
  let notify: @Sendable () -> Void
  var target: FrameTarget?
  var clock: FrameClock?
  let recorder = FrameRecorder()
  /// 全体に載っている面（面自身の置き場）。
  var surface: SurfaceSlot?
  /// 面の並びの置き場の箱（面の並びの置き場だけ）。
  let stack: PlaceBox?
  /// 最後に描いたコマの置き場の材料の版と、描いた面（面の並びの置き場だけ）。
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

  init(id: Int, scroll: ScrollBox, stack: PlaceBox?, notify: @escaping @Sendable () -> Void) {
    self.id = id
    self.scroll = scroll
    self.stack = stack
    self.notify = notify
  }

  /// 並びが描く絵の画像の地図。
  func pictures(_ device: MTLDevice) -> ZoneResources {
    if let pictureResources { return pictureResources }
    let resources = ZoneResources(device: device)
    pictureResources = resources
    return resources
  }

  /// 全体に載っている面 `slot` の材料を引き取り、まだ受け取っていない変わった行と打鍵を受け取る。スクロールの箱は、
  /// 引き取った版より前の材料に組む位置を捨てる。
  func take(_ slot: SurfaceSlot) -> FrameMaterial {
    let material = slot.material.take()
    scroll.taken(material: material.revision)
    slot.receive(material)
    keystrokes += material.keystrokes
    return material
  }
}
