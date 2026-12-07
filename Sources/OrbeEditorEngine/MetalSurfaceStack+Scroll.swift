import AppKit
import OrbeEditorCore
import simd

/// 出した区画の列——区画の id・描画スレッドへ渡した区画（見えている先頭を保つずらしに使う面を引く）・上端。
struct CommittedSections {
  /// 出したときの、区画の上端と高さの覚えの鍵（→ `MetalSurfaceStack.geometryKey`）と、区画の列を丸ごと置いた版。
  let key: [Int]
  let list: Int
  let ids: [AnyHashable]
  let sections: [PlaceSection]
  let geometry: StackGeometry
}

/// なめらかに送る目的地——区画 `id` の上端から `offset` 下の位置と、送る動き。`committedY` は、最後に目的地を渡した
/// ときの並びの縦の位置。
struct GlideTarget {
  let id: AnyHashable
  var offset: Double
  let glide: ScrollGlide
  var committedY: Double

  /// 並びの縦の位置を `y` として覚えた目的地。
  func committed(at y: Double) -> GlideTarget {
    var target = self
    target.committedY = y
    return target
  }
}

/// 並びの位置——載っている面から見た位置、面が置いた位置、量で動かすキー、見えている先頭を保つずらし、なめらかに送る
/// 目的地。
extension MetalSurfaceStack {
  /// まだ出していないなめらかな送りの縦の目的地を、最新の区画の上端で出し直す（出す前に上の区画の高さが変わった分を
  /// 反映する）。
  func resolvePendingGlide() {
    guard pendingPosition != nil, let target = pendingGlide, let index = indexByID[target.id] else {
      return
    }
    pendingPosition?.y = geometry.top(index) + target.offset
  }

  /// なめらかに送っている間に、目的地の縦の位置か見えている先頭のずらし `shift` が変わっていれば、新しい縦の目的地を
  /// 返す（動きの続きとして縦の目的地だけを替える）。着いたか止まったか、区画が列から消えたなら、目的地を捨てる。
  func retargetGlide(shift: Double, at t: Double) -> Double? {
    guard pendingPosition == nil, let target = glideTarget else { return nil }
    guard place.scroll.isGliding(at: t), let index = indexByID[target.id] else {
      glideTarget = nil
      return nil
    }
    let nextY = geometry.top(index) + target.offset
    guard nextY != target.committedY || shift != 0 else { return nil }
    glideTarget = target.committed(at: nextY)
    return nextY
  }

  /// 着いたか止まったか、区画が列から消えたなめらかな送りの目的地を捨てる。
  func pruneGlideTarget(at t: Double) {
    guard let target = glideTarget else { return }
    if !place.scroll.isGliding(at: t) || indexByID[target.id] == nil { glideTarget = nil }
  }

  /// 進行中および出す前のなめらかな送りを今の位置で止める。
  func stopGlide() {
    if pendingGlide != nil {
      pendingPosition = nil
      pendingGlide = nil
    }
    glideTarget = nil
    guard place.scroll.stopGlide(at: CACurrentMediaTime()) else { return }
    place.wake()
    for surface in mounted { surface.refreshViewport() }
    refreshSections()
  }

  /// 載っている面 `surface` から見た今の位置と範囲——縦の位置は並びの位置から区画の上端を引いたもの（面の範囲に収めない。
  /// 面が見えている範囲より下に在れば負）、横の位置は並びの横の位置（折り返す面は 0）、範囲は面自身の範囲（見えている大きさは
  /// 面の本文の幅と、並びの高さから帯の高さを引いた高さ）。俯瞰を描く面の範囲は、横の範囲の端が並びと同じになる最も長い
  /// 行の幅も持つ。出す前の、並びの範囲・見えている先頭を保つずらし・置いた位置（取引の中で面が置いた位置を含む）を当てた値。
  func scrollState(of surface: MetalTextSurface, at t: Double) -> (
    position: SIMD2<Double>, limits: ScrollPhysics.Limits
  ) {
    let (shown, top) = shownState(of: surface, at: t)
    var limits = ScrollPhysics.Limits()
    (surface.pending.limits ?? surface.stackedLimits)?.apply(to: &limits)
    if surface.arrangement.placing.drawsOverview {
      limits.longestLine = shown.limits.longestLine - shown.limits.viewport.x + limits.viewport.x
    }
    let position = shown.position
    return (SIMD2(limits.wraps ? 0 : position.x, position.y - top), limits)
  }

  /// 載っている面 `surface` の見えている範囲を出す縦の位置——並びの位置を並びの範囲に収めてから、区画の上端を引いたもの
  /// （端を越えて見せている間も、端への戻りの間も、端の位置で数える）。出す前の値を当てるのは `scrollState` と同じ。
  func viewportY(of surface: MetalTextSurface, at t: Double) -> Double {
    let (shown, top) = shownState(of: surface, at: t)
    return shown.limits.clampedY(shown.position) - top
  }

  /// 今見せている並びの位置と並びの範囲（出す前の、並びの範囲・見えている先頭を保つずらし・置いた位置——取引の中で面
  /// `surface` が置いた位置を含む——を当てた値）と、面の区画の上端。
  private func shownState(of surface: MetalTextSurface, at t: Double) -> (
    shown: (position: SIMD2<Double>, limits: ScrollPhysics.Limits), top: Double
  ) {
    let top = top(of: surface) ?? 0
    var placed = pendingPosition
    if let request = surface.transaction?.scrollTo, !request.isEmpty {
      let now = place.scroll.peek(
        at: t, shift: anchorShift(at: t), limits: limits(), place: pendingPosition
      ).position
      let p = surface.position(
        request, over: SIMD2(now.x, now.y - top),
        lineCount: surface.currentContent?.text.lineCount ?? 1)
      placed = SIMD2(p.x, p.y + top)
    }
    let shown = place.scroll.peek(
      at: t, shift: anchorShift(at: t), limits: limits(), place: placed)
    return (shown, top)
  }

  /// 位置 `p`（載っている面 `surface` の座標）を、並びの範囲に収める。
  func clamp(_ p: SIMD2<Double>, of surface: MetalTextSurface) -> SIMD2<Double> {
    let top = top(of: surface) ?? 0
    let maximum = simd_max(place.scroll.peek(at: CACurrentMediaTime()).limits.maximum, .zero)
    return SIMD2(min(max(0, p.x), maximum.x), min(max(-top, p.y), maximum.y - top))
  }

  /// 載っている面 `surface` が、面の座標で置いた位置 `p` を、並びの位置として置く（`glide` があれば、そこへなめらかに
  /// 送る——目的地は、面の区画の中の位置として覚える）。
  func place(_ p: SIMD2<Double>, from surface: MetalTextSurface, glide: ScrollGlide? = nil) {
    let index = indexBySurface[ObjectIdentifier(surface)]
    let top = index.map { geometry.top($0) } ?? 0
    var target: GlideTarget?
    if let glide, let index {
      target = GlideTarget(id: sections[index].id, offset: p.y, glide: glide, committedY: top + p.y)
    }
    placePosition(SIMD2(p.x, p.y + top), toward: target)
  }

  /// 出す前の置いた位置を、縦に `dy` ずらす（置いた後に、宛先の区画の基準面の見えている先頭の所が縦の並びの変化で
  /// 動いた）。なめらかな送りの未 flush 目的地は `shiftGlideOffset` と `resolvePendingGlide` が追従するため触らない。
  func shiftPendingPosition(
    by dy: Double, from surface: MetalTextSurface, beforeHeight: Double
  ) {
    guard pendingGlide == nil, let y = pendingPosition?.y,
      let index = indexBySurface[ObjectIdentifier(surface)],
      sections[index].anchorSurface === surface
    else { return }
    let top = geometry.top(index)
    guard y >= top, index == sections.count - 1 || y < top + sections[index].band + beforeHeight
    else { return }
    pendingPosition?.y += dy
  }

  /// 載っている面 `surface` の縦の並びが変わった——なめらかな送りの目的地がこの面の区画の内部（`offset > 0`）にあり、
  /// この面がその区画の基準面なら、`offset` の位置の移動量 `shift(offset)` だけ目的地を追従させる。
  func shiftGlideOffset(from surface: MetalTextSurface, shift: (Double) -> Double) {
    guard let index = indexBySurface[ObjectIdentifier(surface)],
      sections[index].anchorSurface === surface
    else { return }
    let id = sections[index].id
    if var pending = pendingGlide, pending.id == id, pending.offset > 0 {
      pending.offset = max(0, pending.offset + shift(pending.offset))
      pendingGlide = pending
    }
    if var target = glideTarget, target.id == id, target.offset > 0 {
      target.offset = max(0, target.offset + shift(target.offset))
      glideTarget = target
    }
  }

  /// 出す前のずらし・範囲・置いた位置を当てた、今の並びの位置。
  var shownPosition: SIMD2<Double> {
    let t = CACurrentMediaTime()
    return place.scroll.peek(
      at: t, shift: anchorShift(at: t), limits: limits(), place: pendingPosition
    ).position
  }

  /// PageUp・PageDown——並びの見えている高さ（上端に留まった帯の下から数える）から 1 行を残した量ずつ。
  func scrollPages(_ pages: Int) {
    let line = limits().lineHeight
    let y = shownPosition.y
    let top = geometry.sections(from: y, to: y).lowerBound
    let band = sections.indices.contains(top) ? sections[top].band : 0
    scrollBy(Double(pages) * max(line, Double(size.height) - band - line))
  }

  func scrollLines(_ lines: Int) {
    scrollBy(Double(lines) * limits().lineHeight)
  }

  /// Home は並びの頭、End は最後の区画の中身の終わりが見えている下端に来る位置（末尾の余白へは送らない）。横は動かさない。
  func scrollToDocumentEdge(end: Bool) {
    placePosition(SIMD2(shownPosition.x, end ? max(0, geometry.total - Double(size.height)) : 0))
  }

  var horizontalPosition: CGFloat { CGFloat(shownPosition.x) }

  func scroll(toX x: CGFloat) {
    placePosition(SIMD2(Double(x), shownPosition.y))
  }

  private func scrollBy(_ dy: Double) {
    let now = shownPosition
    placePosition(SIMD2(now.x, now.y + dy))
  }

  /// 見えている先頭を保つずらし——最後に出した区画の列で、見えている上端に掛かっていた区画（基準）を、今の列で同じ所に
  /// 見せる量。基準より上の区画の高さの変化は全部ずらす。基準の区画は、中身が同じ面なら、その面の「見えている先頭の行を
  /// 保つずらし」だけずらし（左右の面は右の面のずらし）、それ以外なら区画の頭からの距離を保つ（区画が縮んで距離が高さを
  /// 超えたら、区画の下端）。基準の
  /// 区画が列から消えたら、すぐ後ろに在った区画（無ければすぐ前）の頭を上端に置く。
  func anchorShift(at t: Double) -> Double {
    guard let committed, !committed.ids.isEmpty else { return 0 }
    let y = place.scroll.peek(at: t, shift: 0, limits: nil, place: nil).position.y
    let old = committed.geometry
    let anchor = min(old.sections(from: y, to: y).lowerBound, committed.ids.count - 1)
    let now = geometry
    let same = committed.list == listRevision ? anchor : indexByID[committed.ids[anchor]]
    if let index = same {
      var offset = y - old.top(anchor)
      if let surface = sections[index].anchorSurface,
        committed.sections[anchor].anchorSurface == surface.id
      {
        offset += surface.pending.shift
      } else {
        offset = min(offset, now.height(of: index))
      }
      return now.top(index) + offset - y
    }
    let after = committed.ids[(anchor + 1)...].lazy.compactMap { self.indexByID[$0] }.first
    let before = committed.ids[..<anchor].reversed().lazy.compactMap { self.indexByID[$0] }.first
    return ((after ?? before).map { now.top($0) } ?? 0) - y
  }
}

extension PlaceSection {
  /// 見えている先頭を保つずらしに使う面の番号（→ `MetalSurfaceStack.Section.anchorSurface`）。
  var anchorSurface: Int? {
    switch body {
    case .surface(let surface): surface
    case .pair(_, let right): right
    case .none, .picture, .space: nil
    }
  }
}
