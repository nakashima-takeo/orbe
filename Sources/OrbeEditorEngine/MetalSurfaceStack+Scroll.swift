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

/// なめらかに送る目的地——区画 `id` の上端から `offset` 下の位置（横は `x`）と、送る動き。`top` は、最後に目的地を渡した
/// ときの区画の上端。
struct GlideTarget {
  let id: AnyHashable
  let offset: Double
  let x: Double
  let glide: ScrollGlide
  var top: Double

  /// 区画の上端を `top` として覚えた目的地。
  func at(top: Double) -> GlideTarget {
    var target = self
    target.top = top
    return target
  }
}

/// 並びの位置——載っている面から見た位置、面が置いた位置、量で動かすキー、見えている先頭を保つずらし、なめらかに送る
/// 目的地。
extension MetalSurfaceStack {
  /// なめらかに送っている間に、目的地の区画の上端が変わっていれば（上の区画の高さが変わった）、目的地を出し直して置く
  /// （動きの続きとして目的地だけが替わる）。着いたか止まったか、区画が列から消えたなら、目的地を捨てる。
  func retargetGlide() {
    guard pendingPosition == nil, let target = glideTarget else { return }
    guard place.scroll.isGliding(at: CACurrentMediaTime()), let index = indexByID[target.id] else {
      glideTarget = nil
      return
    }
    let top = geometry.top(index)
    guard top != target.top else { return }
    placePosition(SIMD2(target.x, top + target.offset), toward: target)
  }

  /// 載っている面 `surface` から見た今の位置と範囲——縦の位置は並びの位置から区画の上端を引いたもの（面の範囲に収めない。
  /// 面が見えている範囲より下に在れば負）、横の位置は並びの横の位置（折り返す面は 0）、範囲は面自身の範囲（見えている大きさは
  /// 面の幅と、並びの高さから見出しの高さを引いた高さ）。出す前の、並びの範囲・見えている先頭を保つずらし・置いた位置（取引の
  /// 中で面が置いた位置を含む）を当てた値。
  func scrollState(of surface: MetalTextSurface, at t: Double) -> (
    position: SIMD2<Double>, limits: ScrollPhysics.Limits
  ) {
    let top = top(of: surface) ?? 0
    let placed = surface.transaction?.scrollTo.map { SIMD2($0.x, $0.y + top) } ?? pendingPosition
    let shown = place.scroll.peek(
      at: t, shift: anchorShift(at: t), limits: limits(), place: placed
    ).position
    var limits = ScrollPhysics.Limits()
    (surface.pending.limits ?? surface.stackedLimits)?.apply(to: &limits)
    return (SIMD2(limits.wraps ? 0 : shown.x, shown.y - top), limits)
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
      target = GlideTarget(id: sections[index].id, offset: p.y, x: p.x, glide: glide, top: top)
    }
    placePosition(SIMD2(p.x, p.y + top), toward: target)
  }

  /// 出す前のずらし・範囲・置いた位置を当てた、今の並びの位置。
  var shownPosition: SIMD2<Double> {
    let t = CACurrentMediaTime()
    return place.scroll.peek(
      at: t, shift: anchorShift(at: t), limits: limits(), place: pendingPosition
    ).position
  }

  /// PageUp・PageDown——並びの見えている高さ（上端に留まった見出しの下から数える）から 1 行を残した量ずつ。
  func scrollPages(_ pages: Int) {
    let line = limits().lineHeight
    let y = shownPosition.y
    let top = geometry.sections(from: y, to: y).lowerBound
    let header = sections.indices.contains(top) ? sections[top].header?.height ?? 0 : 0
    scrollBy(Double(pages) * max(line, Double(size.height) - header - line))
  }

  func scrollLines(_ lines: Int) {
    scrollBy(Double(lines) * limits().lineHeight)
  }

  /// Home は並びの頭、End は最後の区画の中身の終わりが見えている下端に来る位置（末尾の余白へは送らない）。横は動かさない。
  func scrollToDocumentEdge(end: Bool) {
    placePosition(SIMD2(shownPosition.x, end ? max(0, geometry.total - Double(size.height)) : 0))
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
