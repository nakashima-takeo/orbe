import AppKit
import OrbeEditorCore
import simd

/// 並びのある時刻の見せ方——出す前の、並びの範囲・位置を保つずらし・置いた位置・相対縦補正量を当てた並びの位置と
/// 範囲と、それを求めた値。載っている面それぞれの位置と範囲は、ここから区画の上端を引いて出す（→ `surfaceView`）。
struct StackShown {
  /// 求めた時刻と、位置を保つずらし・並びの範囲。
  let t: Double
  let shift: Double
  let limits: LimitsUpdate
  /// 出す前の値を当てた並びの位置と範囲。
  let position: SIMD2<Double>
  let scrollLimits: ScrollPhysics.Limits
  /// 求めたときの、見せ方を決める値（→ `MetalSurfaceStack.isCurrent`）。
  let stamp: Stamp

  /// 見せ方を決める値——区画の上端と高さの版・出した回数・main がスクロールの箱の物理を動かした回数・並びの大きさ・出す前の
  /// 置いた位置と相対縦補正量・見せた区画・見えている先頭の行を保つずらしを取った面とそのずらし。
  struct Stamp {
    let geometry: Int
    let flushes: Int
    let scrollRevision: Int
    let size: CGSize
    let pending: PendingPosition?
    let delta: Double
    let revealed: StackSectionID?
    let anchor: MetalTextSurface?
    let anchorShift: Double
  }
}

/// 載っている面 1 つから見た並びの見せ方——面の座標の位置（面の範囲に収めない）・見えている範囲を出す縦の位置（並びの範囲に
/// 収めた位置を面の座標にしたもの）・面の範囲。
struct SurfaceView {
  let position: SIMD2<Double>
  let clampedY: Double
  let limits: ScrollPhysics.Limits
}

extension MetalSurfaceStack {
  /// 時刻 `t` の見せ方（→ `StackShown`）。
  func shown(at t: Double) -> StackShown {
    let anchor = anchor(at: t, geometry: geometry)
    let limits = limits()
    let placed = resolveScroll(at: t, shift: anchor.shift, limits: limits).position
    let peeked = place.scroll.peek(at: t, shift: anchor.shift, limits: limits, place: placed)
    return StackShown(
      t: t, shift: anchor.shift, limits: limits, position: peeked.position,
      scrollLimits: peeked.limits,
      stamp: StackShown.Stamp(
        geometry: geometryVersion, flushes: flushes, scrollRevision: place.scrollRevision,
        size: size, pending: pendingPosition,
        delta: pendingScrollDeltaY, revealed: revealed?.id, anchor: anchor.surface,
        anchorShift: anchor.surface?.pending.shift ?? 0))
  }

  /// 見せ方 `shown` が今も同じか——区画の上端と高さ・出した回数・main がスクロールの箱の物理を動かした回数・並びの大きさ・
  /// 出す前の置いた位置と相対縦補正量・見せた区画・見えている先頭の行を保つずらしのどれも、求めたときから変わっていない。
  func isCurrent(_ shown: StackShown) -> Bool {
    _ = geometry
    let stamp = shown.stamp
    return stamp.geometry == geometryVersion && stamp.flushes == flushes
      && stamp.scrollRevision == place.scrollRevision && stamp.size == size
      && stamp.pending == pendingPosition && stamp.delta == pendingScrollDeltaY
      && stamp.revealed == revealed?.id
      && (stamp.anchor?.pending.shift ?? 0) == stamp.anchorShift
  }

  /// 本体 `body` の間、並びの見せ方を 1 つ共有する（→ `currentShown`）。`shown` を渡せばそれから始め、渡さなければ初めて
  /// 要るときに求める（入れ子は外側の見せ方を引き継ぐ）。終われば、共有していた見せ方を入る前へ戻す。
  func withShown<T>(_ shown: StackShown? = nil, _ body: () -> T) -> T {
    let saved = scopedShown
    if let shown { scopedShown = shown }
    shownScopeDepth += 1
    defer {
      shownScopeDepth -= 1
      scopedShown = saved
    }
    return body()
  }

  /// 今の見せ方。見せ方を共有する処理の中（→ `withShown`）では、共有している見せ方が今も同じ（→ `isCurrent`）ならそれを、
  /// 変わっていれば時刻 `t` で求め直して共有し直す。処理の外では、そのつど時刻 `t` で求める。
  func currentShown(at t: Double = CACurrentMediaTime()) -> StackShown {
    guard shownScopeDepth > 0 else { return shown(at: t) }
    if let scopedShown, isCurrent(scopedShown) { return scopedShown }
    let fresh = shown(at: t)
    scopedShown = fresh
    return fresh
  }

  /// 出す前のずらし・範囲・置いた位置・相対縦補正量を当てた、今の並びの位置。
  var shownPosition: SIMD2<Double> { currentShown().position }

  /// 載っている面 `surface` から見た見せ方 `shown`——縦の位置は並びの位置から区画の上端を引いたもの（面の範囲に収めない。
  /// 面が見えている範囲より下に在れば負）、横の位置は並びの横の位置（折り返す面は 0）、範囲は面自身の範囲（見えている大きさは
  /// 面の本文の幅と、並びの高さから帯の高さを引いた高さ）。俯瞰を描く面の範囲は、横の範囲の端が並びと同じになる最も長い行の
  /// 幅も持つ。`applyingPendingPlace` が偽なら出す前に置いた位置を当てない。取引の中で面が置いた位置は当てる。
  func surfaceView(
    of surface: MetalTextSurface, in shown: StackShown, applyingPendingPlace: Bool = true
  ) -> SurfaceView {
    let top = top(of: surface) ?? 0
    return surfaceView(of: surface, top: top, in: shown, applyingPendingPlace: applyingPendingPlace)
  }

  /// 載っている面それぞれから見た見せ方 `shown`（→ `surfaceView`）。区画の上端は、1 度だけ合わせた覚えから引く。
  func surfaceViews(in shown: StackShown) -> [(surface: MetalTextSurface, view: SurfaceView)] {
    let geometry = geometry
    return mounted.map { surface in
      let top = indexBySurface[ObjectIdentifier(surface)].map { geometry.top($0) } ?? 0
      return (surface, surfaceView(of: surface, top: top, in: shown, applyingPendingPlace: true))
    }
  }

  /// 区画の上端が `top` の面 `surface` から見た見せ方 `shown`（→ `surfaceView`）。
  private func surfaceView(
    of surface: MetalTextSurface, top: Double, in shown: StackShown, applyingPendingPlace: Bool
  ) -> SurfaceView {
    var view =
      applyingPendingPlace
      ? (position: shown.position, limits: shown.scrollLimits)
      : place.scroll.peek(at: shown.t, shift: shown.shift, limits: shown.limits, place: nil)
    if let request = surface.transaction?.scrollTo, !request.isEmpty {
      let p = surface.position(
        request, over: SIMD2(view.position.x, view.position.y - top),
        in: surface.currentContent?.text)
      view = place.scroll.peek(
        at: shown.t, shift: shown.shift, limits: shown.limits, place: SIMD2(p.x, p.y + top))
    }
    var limits = ScrollPhysics.Limits()
    (surface.pending.limits ?? surface.stackedLimits)?.apply(to: &limits)
    if surface.arrangement.placing.drawsOverview {
      limits.longestLine = view.limits.longestLine - view.limits.viewport.x + limits.viewport.x
    }
    return SurfaceView(
      position: SIMD2(limits.wraps ? 0 : view.position.x, view.position.y - top),
      clampedY: view.limits.clampedY(view.position) - top, limits: limits)
  }

  /// 載っている面 `surface` から見た今の位置と範囲（→ `surfaceView`。見せ方は `currentShown`）。
  func scrollState(of surface: MetalTextSurface, at t: Double, applyingPendingPlace: Bool = true)
    -> (position: SIMD2<Double>, limits: ScrollPhysics.Limits)
  {
    let view = surfaceView(
      of: surface, in: currentShown(at: t), applyingPendingPlace: applyingPendingPlace)
    return (view.position, view.limits)
  }
}

/// 取引の確定の間に、並びごとの見せ方を 1 回だけ求めて配る（確定する面の位置の決め方と、見えている範囲の知らせ）。確定の途中で
/// 見せ方を決める値が変われば求め直す（→ `MetalSurfaceStack.isCurrent`）。
@MainActor
final class StackShownCache {
  private let t = CACurrentMediaTime()
  private var shown: [ObjectIdentifier: StackShown] = [:]

  /// 並び `stack` の見せ方。
  func shown(of stack: MetalSurfaceStack) -> StackShown {
    let id = ObjectIdentifier(stack)
    if let cached = shown[id], stack.isCurrent(cached) { return cached }
    let fresh = stack.shown(at: t)
    shown[id] = fresh
    return fresh
  }
}
