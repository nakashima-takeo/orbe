import AppKit
import Metal
import OrbeEditorCore
import QuartzCore
import os

/// 1 コマを組み立てて Metal へ符号化し、画面（または画面外）へ出す。描画スレッドだけが触る。
///
/// キャレットの点滅は時刻から決める。描くものが変わらなければ刻みを止め、焦点のある面は、次に表示が切り替わった後の最初の
/// 刻みの半刻み前にだけ run loop のタイマーで自分を起こし、その場でその刻みへ描いてすぐ止める（点滅 1 回で 1 回だけ起きる）。
///
/// コマは置き場ごとに描く（→ `PlaceSlot`）。どの置き場のためにも待たない——置き場ごとに「画面に出ていないコマ」を数え、上限の
/// 置き場はそのコマを飛ばす（`nextDrawable` は
/// 実際には待たない）。GPU の空きも待たずに数える。飛ばしたコマは、画面に出た知らせを受けた時点で次の刻みを待たずに描く。
/// 位置は描く直前にコマの予定時刻で読む（指の出来事をできるだけ新しく入れる）。描くものが変わらないコマが続いたら、
/// その置き場の刻みを止め、箱に書かれて起こされたら、その場で 1 コマ描いてから刻みに戻る。コマを出した後、ミニマップが
/// 動いていれば次のコマが要りそうなまとまりを作っておく（`MinimapCells.prefetch`）。
final class Renderer {
  let device: MTLDevice
  let queue: MTLCommandQueue
  let gate: PipelineGate
  let fonts = FontRegistry()
  private var atlases: [AtlasKey: GlyphAtlas] = [:]
  private var slots: [Int: SurfaceSlot] = [:]
  private var places: [Int: PlaceSlot] = [:]
  /// 命令の列ごとの instance の buffer（使用中の印つき）。使用中の数が GPU に出して終わっていない命令の列の数。
  var buffers: [(buffer: MTLBuffer, busy: Bool)] = []
  private var frameCounter = 0
  /// 描画スレッドの時間制約に申告した表示の刻み（秒）。
  private var framePeriod: Double?
  /// GPU に出して終わっていない命令の列の上限。
  static let gpuLimit = 3
  /// 描くものが変わらないコマがこれだけ続いたら刻みを止める。
  static let idleTicksBeforePause = 2
  /// 起こされてその場で描くのに要る、次に画面に出る刻みまでの残り（命令を出し終える余裕 1ms と、1 コマの CPU の上限
  /// 1ms）。足りなければ次の刻みで描く。
  static let wakeBudget = 0.002
  /// 止めてから、ジェスチャーの要約を締めるまで（OS の momentum が続くか・main の詰まりが明けるかを見届ける）。
  static let gestureSettle = 0.3

  init(device: MTLDevice) {
    self.device = device
    queue = device.makeCommandQueue()!
    gate = PipelineGate(device: device) {
      RenderThread.shared.perform { $0.pipelinesDidBecomeReady() }
    }
  }

  // MARK: - 面と置き場の出入り

  func attach(id: Int, boxes: SurfaceBoxes, config: SurfaceConfig) {
    slots[id] = SurfaceSlot(id: id, boxes: boxes, config: config, device: device)
  }

  /// 面が閉じた。載っている置き場から外し、組版のキャッシュと写しの最後の参照をここ（描画スレッド）で手放す。
  func detach(_ id: Int) {
    guard let slot = slots.removeValue(forKey: id) else { return }
    for place in places.values where place.surface === slot { place.surface = nil }
    _ = slot.material.clear()
  }

  /// 置き場を足す。`stack` は面の並びの置き場の箱（面自身の置き場は nil）。
  func attachPlace(
    id: Int, scroll: ScrollBox, stack: PlaceBox? = nil, notify: @escaping @Sendable () -> Void
  ) {
    places[id] = PlaceSlot(id: id, scroll: scroll, stack: stack, notify: notify)
  }

  /// 面 `surface` を置き場 `place` の全体に載せる。
  func mount(_ surface: Int, on place: Int) {
    places[place]?.surface = slots[surface]
  }

  /// 面 `surface` を、全体に載っている置き場から外す（面の並びは、置き場の材料の区画の列から面を引く）。
  func unmount(_ surface: Int) {
    for place in places.values where place.surface?.id == surface {
      place.surface = nil
      wake(place.id)
    }
  }

  /// 置き場が閉じた。刻みを外す。スクロールを共にしていた相手は、狭まった範囲に収めた位置を描き直し、見えている範囲を
  /// main で出し直す（置き場は閉じる前に箱から寄与を外している）。
  func detachPlace(_ id: Int) {
    guard let place = places.removeValue(forKey: id) else { return }
    place.blinkTimer.map { CFRunLoopTimerInvalidate($0) }
    place.clock?.invalidate()
    place.recorder.flush()
    place.recorder.flushTyping()
    for partner in place.scroll.partners {
      wake(partner)
      places[partner]?.notify()
    }
  }

  func bind(_ id: Int, target: FrameTarget, clock: FrameClock) {
    guard let place = places[id] else {
      clock.invalidate()
      return
    }
    place.clock?.invalidate()
    place.target = target
    place.clock = clock
    clock.isPaused = false
  }

  /// 箱に何かが書かれた（または点滅が切り替わる）。止めていた刻みを再開し、次に画面に出る刻みまでに描き終えられるなら、
  /// 刻みを待たずにその場で 1 コマ描く（止まっていた置き場の最初の変化が、次の刻みまでの待ちのぶん遅れない）。刻みが
  /// 走っている間は次の刻みに任せる。
  func wake(_ id: Int) {
    guard let place = places[id] else { return }
    place.blinkTimer.map { CFRunLoopTimerInvalidate($0) }
    place.blinkTimer = nil
    place.idleTicks = 0
    guard let clock = place.clock, clock.isPaused else { return }
    clock.isPaused = false
    let now = CACurrentMediaTime()
    let target = clock.nextTarget(after: now)
    guard target - now > Self.wakeBudget else { return }
    tick(id, target: target)
  }

  func slot(_ id: Int) -> SurfaceSlot? { slots[id] }

  func place(_ id: Int) -> PlaceSlot? { places[id] }

  /// このコマで描画スレッドがスクロールの状態を動かした（戻り・横の寄せ・範囲の伸び）。共にする置き場の止めていた刻みを
  /// 再開する（次の刻みで描く）。
  private func wakePartners(_ place: PlaceSlot) {
    for id in place.scroll.partners {
      guard let partner = places[id], let clock = partner.clock, clock.isPaused else { continue }
      partner.idleTicks = 0
      clock.isPaused = false
    }
  }

  private func pipelinesDidBecomeReady() {
    for id in places.keys { wake(id) }
  }

  private struct AtlasKey: Hashable {
    var scale: CGFloat
    var space: CGColorSpace
  }

  func atlas(scale: CGFloat, space: CGColorSpace) -> GlyphAtlas {
    let key = AtlasKey(scale: scale, space: space)
    if let atlas = atlases[key] { return atlas }
    let atlas = GlyphAtlas(device: device, scale: scale, space: space, fonts: fonts)
    atlases[key] = atlas
    return atlas
  }

  // MARK: - 1 コマ

  /// 置き場 `id` の刻みごとに呼ばれる。`target` はこのコマが画面に出る予定の時刻。
  func tick(_ id: Int, target: Double) {
    guard let place = places[id], let clock = place.clock, let frameTarget = place.target else {
      return
    }
    guard let pipelines = gate.ready else {
      pause(place, clock)
      return
    }
    // 刻みの長さは最初の呼び出しまで分からず、画面を移れば変わる。
    place.recorder.period = clock.period
    adoptFramePeriod()
    let tick = Tick(
      place: place, clock: clock, frameTarget: frameTarget, target: target, pipelines: pipelines)
    if let box = place.stack {
      tickStack(tick, box)
    } else {
      tickSurface(tick)
    }
  }

  /// 刻み 1 つ——置き場・刻み・描画先・このコマが画面に出る予定の時刻・描く準備の済んだパイプライン。
  struct Tick {
    let place: PlaceSlot
    let clock: FrameClock
    let frameTarget: FrameTarget
    let target: Double
    let pipelines: PipelineGate.Pipelines
  }

  /// 符号化したコマ 1 つ（→ `present`）。`moved` は描画スレッドがスクロールの状態を動かした（横の寄せ・範囲の伸び）、
  /// `fieldRevealed` は入力欄の横の送りが動いた。
  struct Drawn {
    let frame: ScrollBox.Frame
    let target: Double
    let began: Double
    let caretVisible: Bool
    let shaped: Bool
    let mismatch: Bool
    let atlasDirty: Bool
    let moved: Bool
    let fieldRevealed: Bool
  }

  /// 符号化したコマを画面へ出し、置き場の覚え（描いた位置・点滅・打鍵）を進め、コマを記録する。描画スレッドが位置を
  /// 動かしたら main へ知らせ、スクロールを共にする置き場を起こす。
  func present(
    _ place: PlaceSlot, _ drawn: Drawn, _ commands: MTLCommandBuffer, _ acquired: AcquiredFrame,
    bufferIndex: Int
  ) {
    let frame = drawn.frame
    frameCounter += 1
    let frameID = frameCounter
    let id = place.id
    place.unpresented += 1
    let moving = place.drawnPosition != frame.position
    let wasReturning = place.returning
    place.drawnScroll = frame.revision
    place.drawnCaretVisible = drawn.caretVisible
    let keystrokes = place.keystrokes
    place.keystrokes.removeAll(keepingCapacity: true)
    place.drawnPosition = frame.position
    place.returning = frame.returning
    place.atlasDirty = drawn.atlasDirty
    commands.addCompletedHandler { _ in
      RenderThread.shared.perform { $0.commandsDidComplete(bufferIndex) }
    }
    acquired.present(commands) { time in
      RenderThread.shared.perform { $0.presented(id, frame: frameID, time: time) }
    }
    commands.commit()
    let committed = CACurrentMediaTime()
    place.recorder.drew(
      FrameRecorder.Drawn(
        frame: frameID, target: drawn.target, cpu: committed - drawn.began, shaped: drawn.shaped,
        committed: committed, events: frame.events, keystrokes: keystrokes, moving: moving,
        gesture: frame.gesture, mismatch: drawn.mismatch))
    if frame.returning || wasReturning || drawn.moved || drawn.fieldRevealed { place.notify() }
    if frame.returning || drawn.moved { wakePartners(place) }
    if let last = keystrokes.max() { scheduleTypingFlush(place.id, after: last) }
  }

  /// 打鍵の塊の区切りの長さだけ次の打鍵が無ければ、塊を締める。
  private func scheduleTypingFlush(_ id: Int, after keystroke: Double) {
    DispatchQueue.global().asyncAfter(deadline: .now() + FrameRecorder.burstGap + 0.1) {
      RenderThread.shared.perform { renderer in
        guard let place = renderer.place(id), place.recorder.lastKeystroke == keystroke else {
          return
        }
        place.recorder.flushTyping()
      }
    }
  }

  var gpuInflight: Int { buffers.filter(\.busy).count }

  /// 描画スレッドの時間制約を、結ばれた置き場の最も短い刻みに合わせる（変わったときだけ申告し直す）。
  private func adoptFramePeriod() {
    guard let period = places.values.compactMap({ $0.clock?.period }).min(), period != framePeriod
    else { return }
    framePeriod = period
    RenderThread.adopt(framePeriod: period)
  }

  /// 刻みを止める。`blinking` のキャレットが点滅していれば `drawn`（最後に描いた、または描かないと決めたコマの予定時刻）の
  /// 後で表示が切り替わる時刻と、`fading`（つまみが消え始める時刻）の早い方から最初の刻みの、半刻み前に起きるタイマーを
  /// 置く——起きたその場で、その刻みへ切り替わった表示を描ける（刻みを再開して、タイマーと刻みの 2 回起きることがない）。
  /// 両方を渡すのは見えていて描き終えた面だけ（`fading` はコマを組むときにしか進まないので、描かない面へ渡すと過ぎた
  /// 時刻で起き続ける）。
  func pause(
    _ place: PlaceSlot, _ clock: FrameClock, blinking caret: CaretMaterial? = nil,
    after drawn: Double = 0, fading: Double? = nil
  ) {
    let blink = caret?.nextBlink(after: drawn)
    let next = [blink, fading].compactMap { $0 }.min()
    if place.blinkTimer == nil, let next {
      let id = place.id
      let wake = clock.nextTarget(after: next) - clock.period / 2
      let fire = CFAbsoluteTimeGetCurrent() + max(0, wake - CACurrentMediaTime())
      let timer = CFRunLoopTimerCreateWithHandler(nil, fire, 0, 0, 0) { _ in
        RenderThread.shared.onThread { $0.wake(id) }
      }
      CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .defaultMode)
      place.blinkTimer = timer
    }
    guard !clock.isPaused else { return }
    clock.isPaused = true
    guard place.recorder.gesture != nil else { return }
    let id = place.id
    let drawn = place.recorder.drawnCount
    DispatchQueue.global().asyncAfter(deadline: .now() + Self.gestureSettle) {
      RenderThread.shared.perform { $0.flushGesture(id, ifNothingDrawnSince: drawn) }
    }
  }

  /// 止めてから次のコマを描いていなければ、ジェスチャーを締める（main が詰まって刻みが止まっただけなら締めない）。
  private func flushGesture(_ id: Int, ifNothingDrawnSince drawn: Int) {
    guard let place = places[id], place.recorder.drawnCount == drawn else { return }
    place.recorder.flush()
  }

  /// コマが画面に出た（捨てられた）。飛ばしたコマがあれば、次の刻みを待たずに描く。
  private func presented(_ id: Int, frame: Int, time: Double?) {
    guard let place = places[id] else { return }
    place.unpresented -= 1
    place.recorder.presented(frame: frame, time: time)
    guard place.owed, let clock = place.clock else { return }
    place.owed = false
    tick(id, target: clock.nextTarget(after: CACurrentMediaTime()))
  }

  private func commandsDidComplete(_ index: Int) {
    buffers[index].busy = false
  }

  static func pixelSize(_ material: FrameMaterial) -> (width: Int, height: Int) {
    pixelSize(size: material.size, scale: material.scale)
  }

  static func pixelSize(size: CGSize, scale: CGFloat) -> (width: Int, height: Int) {
    (Int((size.width * scale).rounded()), Int((size.height * scale).rounded()))
  }

}
