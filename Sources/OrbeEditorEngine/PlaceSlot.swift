import AppKit
import Metal
import simd

/// 置き場 1 つぶんの描画スレッドの持ち物——描画先・刻み・コマの記録・コマを描くかの覚え・点滅のタイマー。置き場は面の並びの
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

  init(id: Int, scroll: ScrollBox, box: PlaceBox, notify: @escaping @Sendable () -> Void) {
    self.id = id
    self.scroll = scroll
    self.box = box
    self.notify = notify
  }

  /// 並びが描く絵の画像の地図。
  func pictures(_ device: MTLDevice) -> ZoneResources {
    if let pictureResources { return pictureResources }
    let resources = ZoneResources(device: device)
    pictureResources = resources
    return resources
  }
}
