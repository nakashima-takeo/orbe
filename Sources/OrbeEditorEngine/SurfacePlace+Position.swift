import AppKit
import OrbeEditorCore
import QuartzCore
import simd

/// 位置が変わった後の道と、ポインタの引き直し。位置が変わりうる出来事（指のスクロール・描画スレッドだけが進める動き・
/// なめらかな送りの停止・出す 1 か所）の後は、どれも同じ 1 本の道（`syncAfterPositionChange`）を通り、載っている面の見えて
/// いる範囲・近くの区画の見出し・見えている区画の知らせを、同じ 1 回の見せ方から更新する。ポインタは、位置・区画の上端・
/// 並びの大きさの変化では印を付け（`markPointerDirty`）、出す 1 か所で、箱へ出す前にまとめて引き直す。面の取引の確定と
/// 並びの絵の描き直しで当たりが変われば、その場で引き直す（`refreshPointerNow`。絵の持ち主は、描き直させた処理の中で
/// ホバーの変化を受け取る）。
extension SurfacePlace {
  /// 位置が変わった後の道——並びの今の見せ方を 1 回だけ読み（`reusing` が今も同じならそれを使う）、最後に通したときと
  /// 同じなら何もしない。変わっていれば、載っている面それぞれへその面から見た位置と範囲を渡して見えている範囲を更新させ、
  /// 同じ位置で近くの区画の見出しを問い、見えている区画と近くの区画の変化を載せる側へ知らせ、位置か区画の上端が動いていれば
  /// ポインタを引き直す印を付ける。読んだ見せ方を返す。
  @discardableResult
  func syncAfterPositionChange(reusing reused: StackShown? = nil) -> StackShown {
    let shown = currentShown(reusing: reused)
    let key = PositionKey(shown, in: stack)
    guard key != synced else { return shown }
    synced = key
    for (surface, view) in stack.surfaceViews(in: shown) {
      surface.refreshViewport(position: view.position, clampedY: view.clampedY, limits: view.limits)
    }
    stack.refreshSections(at: shown.position.y)
    markPointerDirtyIfMoved(shown)
    return shown
  }

  /// 載っている面が、見せ方 `shown` で見えている範囲を出し直した——最後に通した見せ方と違えば、次に通すときに打ち切らない。
  func viewportDidRefresh(in shown: StackShown) {
    if let synced, synced != PositionKey(shown, in: stack) { self.synced = nil }
  }

  /// 見せ方 `shown` の位置か区画の上端が、最後にポインタを引き直したときから動いていれば、引き直しの印を付ける。
  func markPointerDirtyIfMoved(_ shown: StackShown) {
    if PositionKey.pointer(of: shown, in: stack) != pointerSynced { markPointerDirty() }
  }

  /// ポインタの下の当たりが変わった——出す 1 か所で引き直す印を付ける（ポインタの処理の中で付いた印は捨てる。今のポインタで
  /// 引いている最中なので）。
  func markPointerDirty() {
    guard pointerDepth == 0 else { return }
    pointerDirty = true
    flushLater()
  }

  /// 当たりが変わった——今の見せ方（`reusing` が今も同じならそれ）で、その場でポインタを引き直す（ポインタの処理の中では
  /// 何もしない。今のポインタで引いている最中なので。view が無ければ印を下ろすだけにする）。
  func refreshPointerNow(reusing reused: StackShown? = nil) {
    guard pointerDepth == 0 else { return }
    guard viewIfLoaded != nil else {
      pointerDirty = false
      return
    }
    pointerDirty = true
    refreshPointerIfDirty(at: currentShown(reusing: reused))
  }

  /// 並びの今の見せ方——`reused` が今も同じならそれ、違えば今の時刻で求める。
  private func currentShown(reusing reused: StackShown?) -> StackShown {
    if let reused, stack.isCurrent(reused) { return reused }
    return stack.shown(at: CACurrentMediaTime())
  }

  /// ポインタを引く処理（ポインタの出来事・引き直し・ホバーを移す処理）。中で付いた引き直しの印は捨て、中からの引き直しは
  /// 入れ子にしない。処理の中の当たりと位置は、並びの見せ方を 1 つ共有して引く（`shown` を渡せばそれから。→
  /// `MetalSurfaceStack.withShown`）。
  func pointerScope(shown: StackShown? = nil, _ body: () -> Void) {
    pointerDepth += 1
    stack.withShown(shown, body)
    pointerDepth -= 1
  }

  /// ポインタを引く処理の最中。
  var isRefreshingPointer: Bool { pointerDepth > 0 }

  /// 載っている面か並びが、ポインタの下で当たりかホバーの状態が変わりうるものを持つ。
  var hasPointerTargets: Bool {
    stack.hasInteractivePointerTargets
      || stack.mounted.contains(where: \.hasInteractivePointerTargets)
  }

  /// ポインタを引いた——ポインタの下で当たりの変わりうるものかホバーの状態を持つかを覚える（次の引き直しで、無くなったものを
  /// 解くため）。
  func notePointerTargets() {
    pointerTargetsHeld = hasPointerTargets
  }

  /// 出す 1 か所の引き直し——印が付いていれば下ろし、見せ方 `shown` の位置と区画の上端を引き直した所として覚え、載っている面か
  /// 並びがポインタの下で当たりの変わりうるものかホバーの状態を持つ（前に引いたときに持っていた場合も、解くために）ときだけ、
  /// 窓の今のポインタの位置で引き直す。
  func refreshPointerIfDirty(at shown: StackShown) {
    guard pointerDirty else { return }
    pointerDirty = false
    pointerSynced = PositionKey.pointer(of: shown, in: stack)
    guard hasPointerTargets || pointerTargetsHeld else { return }
    viewIfLoaded?.refreshPointer(at: shown)
  }
}

/// 位置が変わった後の道を打ち切る鍵——並びの位置と範囲・区画の列を丸ごと置いた版・区画の版・区画の上端と高さの版・近くの区画の
/// 余白。
struct PositionKey: Equatable {
  let position: SIMD2<Double>
  let limits: ScrollPhysics.Limits
  let list: Int
  let sections: Int
  let geometry: Int
  let nearby: CGFloat

  /// 並び `stack` の見せ方 `shown` の鍵。
  @MainActor
  init(_ shown: StackShown, in stack: MetalSurfaceStack) {
    position = shown.position
    limits = shown.scrollLimits
    list = stack.listRevision
    sections = stack.sectionsRevision
    geometry = stack.geometryVersion
    nearby = stack.layout.nearbyScreens
  }

  /// ポインタの下の当たりを決める部分（位置と区画の上端）。
  var pointer: PointerKey {
    PointerKey(position: position, list: list, sections: sections, geometry: geometry)
  }

  /// 並び `stack` の見せ方 `shown` の、ポインタの下の当たりを決める部分。
  @MainActor
  static func pointer(of shown: StackShown, in stack: MetalSurfaceStack) -> PointerKey {
    PointerKey(
      position: shown.position, list: stack.listRevision, sections: stack.sectionsRevision,
      geometry: stack.geometryVersion)
  }
}

/// ポインタを引き直した位置と区画の上端——並びの位置・区画の列を丸ごと置いた版・区画の版・区画の上端と高さの版。
struct PointerKey: Equatable {
  let position: SIMD2<Double>
  let list: Int
  let sections: Int
  let geometry: Int
}
