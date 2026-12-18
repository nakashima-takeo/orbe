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
  /// 縦の位置のずらし（縦の並びが見えている所より上で変わった。範囲と位置より先に当てる）。
  var shift: Double = 0
  /// 最も長い行をこの版以降の写しで測り直す。
  var remeasure: Int?

  var isEmpty: Bool {
    writes.isEmpty && limits == nil && remeasure == nil && shift == 0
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

  /// 縦の位置 `y` をこの範囲（`0...max(0, lastTop)`）へ収める。
  func clampY(_ y: Double) -> Double {
    min(max(0, y), max(0, lastTop))
  }
}

/// 出す 1 か所と、出すきっかけ。置き場が描画スレッドへ出す道はここだけで（並びに載っていない面は、面の材料の箱へ直に
/// 書く。→ `MetalTextSurface.flush`）、きっかけは 2 つ——面自身の入力（キー・マウス・スクロール・IME の呼び出し・俯瞰の
/// ドラッグ）と描画スレッドだけが進める動きの知らせの処理の一番外側の終わりと、main の runloop の 1 周の終わり（Orbe から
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

  /// 出す——出す前の状態を当てた見せ方で、近くの区画の見出しの絵を問い、位置か区画の上端が最後にポインタを引き直したときから
  /// 変わったか引き直しの印が付いていれば引き直し（ホバーの書き込みも同じ 1 回で出す）、出す前の状態があれば箱へ出し
  /// （→ `commit`）、位置が変わった後の道を通し、送りが終わっていれば知らせる。出す前のなめらかな送りがあれば、見せ方は送りの
  /// 目的地を置いた位置で、箱へ出すと今の位置から送り始めるので、ポインタは箱へ出した後に位置が変わった後の道で求めた見せ方
  /// （送りの始まりの位置）で引き直す（ホバーの書き込みは次に出す 1 回で出る）。なめらかな送りの目的地が残っていれば、出す前の
  /// 状態が無くても着地済みのものを捨てて同じ道を通す。出す前の状態も、送りの目的地も、引き直しの印も無ければ何もしない。
  /// 見せ方は、位置が変わった後の道から引き継いだもの（→ `scroll`・`scrollDidAdvance`）が、出す前の状態が無く今も同じなら
  /// それを使い、箱へ出さなければ位置が変わった後の道にも同じものを渡す。
  func flush() {
    FlushScheduler.shared.cancel(self)
    let inherited = pendingInputShown
    pendingInputShown = nil
    let now = CACurrentMediaTime()
    let wasGliding = stack.glideTarget != nil || stack.activeGlide
    guard hasChanges || wasGliding || pointerDirty else { return }
    if !hasChanges, wasGliding { stack.pruneGlideTarget(at: now) }
    let shown =
      if let inherited, !hasChanges, stack.isCurrent(inherited) {
        inherited
      } else {
        stack.shown(at: now)
      }
    stack.paintHeaders(at: shown.position.y)
    let startsGlide = stack.hasPendingGlide
    if !startsGlide {
      markPointerDirtyIfMoved(shown)
      refreshPointerIfDirty(at: shown)
    }
    let commits = hasChanges
    if commits { commit() }
    let synced = syncAfterPositionChange(reusing: commits ? nil : shown)
    if startsGlide {
      markPointerDirtyIfMoved(synced)
      refreshPointerIfDirty(at: synced)
    }
    // 引き直しの印で頼んだ出す 1 回は、出すものが残っていなければ取り消す（印は引き直し済み）。
    if !hasChanges, !pointerDirty { FlushScheduler.shared.cancel(self) }
    stack.notifyGlideEndedIfNeeded()
  }

  /// 出す前の状態がある——並びの変化・置いた位置・相対縦補正量か、載っている面の出す前の状態。
  private var hasChanges: Bool {
    stack.isDirty || stack.pendingPosition != nil || stack.pendingScrollDeltaY != 0
      || stack.mounted.contains { !$0.pending.isEmpty }
  }

  /// 出す前の状態を箱へ出す——なめらかに送っている目的地の区画の上端か内部位置が変わっていれば目的地を出し直し、版 N（置き場の
  /// 材料の版 + 1）を添えて、見えている先頭を保つずらし・並びの範囲・置いた位置（と送る動き）をスクロールの箱へ置き、置き場の
  /// 鍵の中で、置き場の材料と、出す前の状態を持つ面の材料を書き、描画スレッドを 1 回起こす（置き場の材料は面だけが変わっても
  /// 書き、版を進める——描画スレッドは置き場の材料の版と対の位置で描く）。位置を先・材料を後の順でなければ「新しい位置に古い
  /// 本文」のコマが出る。面の範囲は面に覚える。
  private func commit() {
    // 並びの高さは面のまだ出していない本文の行の数で数えるので、面の出す前の状態を引き取る前に求める。
    let limits = stack.limits()
    let scrollNow = CACurrentMediaTime()
    let shift = stack.anchorShift(at: scrollNow)
    let resolved = stack.resolveScroll(at: scrollNow, shift: shift, limits: limits)
    let reshaped = limits != stack.committedLimits
    let write = stack.didFlush(limits: limits, glideTarget: resolved.nextGlideTarget)
    // 見出しを問う処理（近くから外れた見出しの破棄に伴う選択解除）とポインタの引き直しが `keySurface` の出す前の状態と
    // `flushLater()` を起こしうるため、この時点で変更のある面を集め、予約も取り消す。
    let changed = stack.mounted.filter { !$0.pending.isEmpty }
    let outs = changed.map { surface in
      let out = surface.takePending()
      if let limits = out.limits { surface.stackedLimits = limits }
      return out
    }
    FlushScheduler.shared.cancel(self)
    let revision = box.revision + 1
    scroll.commit(
      ScrollBox.Commit(
        material: revision, remeasure: outs.contains { $0.remeasure != nil } ? revision : nil,
        shift: shift, limits: reshaped ? limits : nil, position: resolved.position,
        glide: resolved.glide, retargetGlideY: resolved.retargetGlideY))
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
  }

  /// 描画スレッドを起こす。
  func wake() {
    let id = id
    RenderThread.shared.perform { $0.wake(id) }
  }
}

/// 面から、載っている置き場の出す 1 か所へ（並びに載っていなければ、面の材料の箱へ直に）。
extension MetalTextSurface {
  /// 面自身の入力の一番外側（→ `SurfacePlace.inputScope`。載っていなければ、処理の終わりで面を出す）。
  func inputScope(_ body: () -> Void) {
    guard let place else {
      body()
      flush()
      return
    }
    place.inputScope(body)
  }

  /// 面自身の入力を 1 つの取引で行い、処理の終わりで出す。
  func input(keystroke: Double? = nil, _ body: () -> Void) {
    inputScope { transact(keystroke: keystroke, body) }
  }

  func flushLater() {
    if let place {
      place.flushLater()
    } else {
      FlushScheduler.shared.schedule(self)
    }
  }

  /// 出す。載っていなければ、出す前の状態のうち材料への書き込みだけを面の材料の箱へ書き、範囲・ずらし・測り直しは捨てる
  /// （位置を持たない面。描画スレッドは、載っている面の材料だけを引き取る）。
  func flush() {
    if let place {
      place.flush()
      return
    }
    FlushScheduler.shared.cancel(self)
    let writes = takePending().writes
    guard !writes.isEmpty else { return }
    material.update { material in
      for write in writes { write(&material) }
    }
  }

  /// 一緒に確定する面——自分と、相手（先に結んだ面が先）。
  var pairGroup: [MetalTextSurface] {
    guard let partner else { return [self] }
    return leadsPair ? [self, partner] : [partner, self]
  }

  /// main から見た今の位置と範囲（→ `SurfacePlace.scrollState(of:at:applyingPendingPlace:)`。載っていなければ原点と空の範囲）。
  func scrollState(at t: Double = CACurrentMediaTime(), applyingPendingPlace: Bool = true) -> (
    position: SIMD2<Double>, limits: ScrollPhysics.Limits
  ) {
    place?.scrollState(of: self, at: t, applyingPendingPlace: applyingPendingPlace)
      ?? (.zero, ScrollPhysics.Limits())
  }
}

/// 出す 1 か所を持つもの——置き場と、並びに載っていない面（通し番号は、面と置き場で共有する 1 つの列）。
@MainActor
protocol Flushing: AnyObject {
  var id: Int { get }
  func flush()
}

extension SurfacePlace: Flushing {}

extension MetalTextSurface: Flushing {}

/// main の runloop の 1 周の終わり（待ちに入る前と、runloop を抜けるとき。共通のモード——既定・イベントの追跡・
/// モーダルのパネル）に、出す前の状態を持つ置き場と面を出す。Core Animation の暗黙の確定と同じ見張り方で、出来事や main の
/// 仕事が途切れず「待ちに入る前」が来ない間も、runloop を抜けるたびに出す。
@MainActor
final class FlushScheduler {
  static let shared = FlushScheduler()

  private final class Entry {
    weak var target: (any Flushing)?
    init(_ target: any Flushing) { self.target = target }
  }

  private var waiting: [Int: Entry] = [:]
  private var observer: CFRunLoopObserver?
  /// main の runloop を起こす口（テストが差し替える）。
  var wakeMain: () -> Void = { CFRunLoopWakeUp(CFRunLoopGetMain()) }

  func schedule(_ target: any Flushing) {
    guard waiting[target.id] == nil else { return }
    waiting[target.id] = Entry(target)
    installIfNeeded()
  }

  func cancel(_ target: any Flushing) {
    waiting[target.id] = nil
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

  /// 待っている置き場と面を出す。出す中で起きた変化（出した面の見えている範囲の知らせへの反応・ホバーの引き直し）が待ちに残れば、
  /// main の runloop をすぐ起こし、次の周の終わりで出す（ここで回しきらない——止まる前提を全経路で持たずに、main を
  /// 眠ったまま残さない）。
  private func flushAll() {
    guard !waiting.isEmpty else { return }
    let entries = waiting.values
    waiting.removeAll()
    for entry in entries { entry.target?.flush() }
    if !waiting.isEmpty { wakeMain() }
  }
}
