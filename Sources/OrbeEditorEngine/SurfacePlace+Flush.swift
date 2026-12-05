import AppKit
import OrbeEditorCore
import QuartzCore
import simd

/// 出す前の状態——面の main 側に積んだ、まだ箱へ書いていない変化。main の読み取り（写し・位置・見えている範囲）はこれを
/// 当てた値を読み、描画スレッドは出した状態（箱）だけを読む。
struct Pending {
  /// 材料の欄の書き込み（積んだ順）。
  var writes: [@Sendable (inout FrameMaterial) -> Void] = []
  /// 積んだ写しのうち最新。
  var content: SurfaceContent?
  /// 縦のスクロールの端と見えている大きさ。
  var limits: LimitsUpdate?
  /// 置く位置（取引が置いた位置と見せ方の位置）と、そこへなめらかに送る動き（nil ならその場で置く）。
  var position: SIMD2<Double>?
  var glide: ScrollGlide?
  /// 縦の位置のずらし（縦の並びが見えている所より上で変わった。範囲と位置より先に当てる）。
  var shift: Double = 0
  /// 最も長い行をこの版以降の写しで測り直す。
  var remeasure: Int?

  var isEmpty: Bool {
    writes.isEmpty && limits == nil && position == nil && remeasure == nil && shift == 0
  }
}

/// 取引が置く範囲の値（描画スレッドが組んだ行で伸ばす最も長い行の幅は含まない）。
struct LimitsUpdate: Equatable, Sendable {
  /// 縦のスクロールの端（→ `ScrollPhysics.Limits.lastTop`）。
  var lastTop: Double
  var lineHeight: Double
  var viewport: SIMD2<Double>
  var cell: Double
  /// 行を折り返している（横の範囲を持たない）。
  var wraps: Bool

  func apply(to limits: inout ScrollPhysics.Limits) {
    limits.lastTop = lastTop
    limits.lineHeight = lineHeight
    limits.viewport = viewport
    limits.cell = cell
    limits.wraps = wraps
  }
}

/// 出す 1 か所と、出すきっかけ。置き場が描画スレッドへ出す道はここだけで、きっかけは 2 つ——面自身の入力（キー・マウス・
/// スクロール・IME の呼び出し・俯瞰のドラッグ）の処理の一番外側の終わりと、main の runloop の 1 周の終わり（Orbe から
/// 始まる呼び出しの並び）。面自身の入力への Orbe の反応は処理の中に同期に入るので、処理の終わりには全部が出す前の状態に
/// 揃っている。同じまとまりで起きたことは、どの呼び手から来ても同じコマに出る。
extension SurfacePlace {
  /// 面自身の入力の一番外側。処理の終わりで出す（入れ子は外側が 1 回だけ出す）。
  func inputScope(_ body: () -> Void) {
    inputDepth += 1
    body()
    inputDepth -= 1
    if inputDepth == 0 { flush() }
  }

  /// 出す前の状態を、入力の処理の終わりか、runloop の 1 周の終わりに出す。
  func flushLater() {
    guard inputDepth == 0 else { return }
    FlushScheduler.shared.schedule(self)
  }

  /// 出す。手順の順番は約束——① 版 N（今の材料の版 + 1）を先に決め、② 版 N を添えてずらし・範囲・位置をスクロールの箱へ置き
  /// （箱は置く前の位置を N より前の材料に組んで残す）、③ 材料の箱へ 1 回書き（版 N になる）、④ 描画スレッドを 1 回起こす。
  /// 描画スレッドは引き取った材料の版に組む位置を描くので、位置を先・材料を後の順でなければ「新しい位置に古い本文」の
  /// コマが出る。出す前の状態が空なら何もしない。
  func flush() {
    if let stack, let box {
      flushStack(stack, box)
      return
    }
    FlushScheduler.shared.cancel(self)
    guard let surface, !surface.pending.isEmpty else { return }
    let out = surface.pending
    surface.pending = Pending()
    let revision = surface.material.revision + 1
    scroll.commit(
      ScrollBox.Commit(
        material: revision, remeasure: out.remeasure, shift: out.shift, limits: out.limits,
        position: out.position, glide: out.glide))
    let written = surface.material.update { material in
      for write in out.writes { write(&material) }
    }
    precondition(written == revision, "描く材料の箱を書くのは main の出す 1 か所だけ")
    wake()
  }

  /// 面の並びの置き場を出す——なめらかに送っている目的地の区画の上端が変わっていれば目的地を出し直し、出した後に見せる位置の
  /// 近くの区画の見出しの絵を問い、版 N（置き場の材料の版 + 1）を添えて、見えている先頭を保つずらし・並びの範囲・置いた位置
  /// （と送る動き）をスクロールの箱へ置き、置き場の鍵の中で、置き場の材料と、出す前の
  /// 状態を持つ面の材料を書く（置き場の材料は面だけが変わっても書き、版を進める——描画スレッドは置き場の材料の版と対の位置で
  /// 描く）。面の範囲は面に覚える。ずらすか置けば、載っている面の見えている範囲を知らせ直す。見えている区画か近くの区画が
  /// 変われば、載せる側へ知らせる。
  private func flushStack(_ stack: MetalSurfaceStack, _ box: PlaceBox) {
    FlushScheduler.shared.cancel(self)
    let changed = stack.mounted.filter { !$0.pending.isEmpty }
    guard !changed.isEmpty || stack.isDirty || stack.pendingPosition != nil else { return }
    stack.retargetGlide()
    stack.paintHeaders(at: stack.shownPosition.y)
    let shift = stack.anchorShift(at: CACurrentMediaTime())
    let placed = stack.pendingPosition
    let glide = stack.pendingGlide?.glide
    // 並びの高さは面のまだ出していない本文の行の数で数えるので、面の出す前の状態を引き取る前に求める。
    let limits = stack.limits()
    let reshaped = limits != stack.committedLimits
    let write = stack.didFlush(limits: limits)
    let outs = changed.map { surface in
      let out = surface.pending
      surface.pending = Pending()
      if let limits = out.limits { surface.stackedLimits = limits }
      return out
    }
    let revision = box.revision + 1
    scroll.commit(
      ScrollBox.Commit(
        material: revision, remeasure: outs.contains { $0.remeasure != nil } ? revision : nil,
        shift: shift, limits: reshaped ? limits : nil, position: placed, glide: glide))
    let written = box.update { material in
      write?(&material)
      for (surface, out) in zip(changed, outs) where !out.writes.isEmpty {
        surface.material.update { material in
          for write in out.writes { write(&material) }
        }
      }
    }
    precondition(written == revision, "置き場の箱を書くのは main の出す 1 か所だけ")
    wake()
    if shift != 0 || placed != nil || reshaped {
      for surface in stack.mounted { surface.refreshViewport() }
    }
    stack.refreshSections()
  }

  /// 描画スレッドを起こす。
  func wake() {
    let id = id
    RenderThread.shared.perform { $0.wake(id) }
  }
}

extension ScrollMotion {
  /// 位置を置くときに送る動き（一瞬なら nil。「視差効果を減らす」の間は、なめらかでも nil）。
  @MainActor var resolvedGlide: ScrollGlide? {
    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : glide
  }
}

/// 面から、載っている置き場の出す 1 か所へ。
extension MetalTextSurface {
  /// 面自身の入力の一番外側（→ `SurfacePlace.inputScope`）。
  func inputScope(_ body: () -> Void) {
    place.inputScope(body)
  }

  /// 面自身の入力を 1 つの取引で行い、処理の終わりで出す。
  func input(keystroke: Double? = nil, _ body: () -> Void) {
    inputScope { transact(keystroke: keystroke, body) }
  }

  func flushLater() {
    place.flushLater()
  }

  func flush() {
    place.flush()
  }

  /// 一緒に確定する面——自分と、相手（先に結んだ面が先）。
  var pairGroup: [MetalTextSurface] {
    guard let partner else { return [self] }
    return leadsPair ? [self, partner] : [partner, self]
  }

  /// main から見た今の位置と範囲（→ `SurfacePlace.scrollState(of:at:)`）。
  func scrollState(at t: Double = CACurrentMediaTime()) -> (
    position: SIMD2<Double>, limits: ScrollPhysics.Limits
  ) {
    place.scrollState(of: self, at: t)
  }
}

/// main の runloop の 1 周の終わり（待ちに入る前と、runloop を抜けるとき。共通のモード——既定・イベントの追跡・
/// モーダルのパネル）に、出す前の状態を持つ置き場を出す。Core Animation の暗黙の確定と同じ見張り方で、出来事や main の
/// 仕事が途切れず「待ちに入る前」が来ない間も、runloop を抜けるたびに出す。
@MainActor
final class FlushScheduler {
  static let shared = FlushScheduler()

  private final class Entry {
    weak var place: SurfacePlace?
    init(_ place: SurfacePlace) { self.place = place }
  }

  private var waiting: [Int: Entry] = [:]
  private var observer: CFRunLoopObserver?
  /// main の runloop を起こす口（テストが差し替える）。
  var wakeMain: () -> Void = { CFRunLoopWakeUp(CFRunLoopGetMain()) }

  func schedule(_ place: SurfacePlace) {
    guard waiting[place.id] == nil else { return }
    waiting[place.id] = Entry(place)
    installIfNeeded()
  }

  func cancel(_ place: SurfacePlace) {
    waiting[place.id] = nil
  }

  private func installIfNeeded() {
    guard observer == nil else { return }
    // 同じ見張りの中で最後に走る（AppKit の配置・表示の見張りが面へ置いた変化も同じ周で出す）。
    let observer = CFRunLoopObserverCreateWithHandler(
      nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue, true,
      CFIndex.max
    ) { _, _ in
      MainActor.assumeIsolated { FlushScheduler.shared.flushAll() }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    self.observer = observer
  }

  /// 待っている置き場を出す。出す中で起きた変化（出した面の見えている範囲の知らせへの反応・ホバーの引き直し）が待ちに残れば、
  /// main の runloop をすぐ起こし、次の周の終わりで出す（ここで回しきらない——止まる前提を全経路で持たずに、main を
  /// 眠ったまま残さない）。
  private func flushAll() {
    guard !waiting.isEmpty else { return }
    let entries = waiting.values
    waiting.removeAll()
    for entry in entries { entry.place?.flush() }
    if !waiting.isEmpty { wakeMain() }
  }
}
