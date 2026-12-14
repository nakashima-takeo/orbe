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

/// 出す前の、並びに置いた位置——一瞬で置く位置か、区画の中の目的地へなめらかに送る頼み。
enum PendingPosition {
  case instant(SIMD2<Double>)
  case glide(PendingGlide)
}

/// 出す前の、なめらかに送る目的地——横の位置と、区画 `id` の上端から `offset` 下の縦の位置と、送る動き。
struct PendingGlide {
  var x: Double
  let id: AnyHashable
  var offset: Double
  let glide: ScrollGlide
}

/// なめらかに送っている目的地——区画 `id` の上端から `offset` 下の位置と、最後に物理へ渡した縦の位置（範囲に収めた値）。
struct GlideTarget {
  let id: AnyHashable
  var offset: Double
  var committedY: Double
}

/// 並びの位置——載っている面から見た位置、面が置いた位置、量で動かすキー、見えている先頭を保つずらし、なめらかに送る
/// 目的地。
extension MetalSurfaceStack {
  /// 位置 `p` を一瞬で置く（出す 1 か所が出す）。
  func placePosition(_ p: SIMD2<Double>) {
    pendingPosition = .instant(p)
    place.flushLater()
  }

  /// 目的地 `target` へなめらかに送る頼みを置く（出す 1 か所が出す）。
  func placeGlide(_ target: PendingGlide) {
    pendingPosition = .glide(target)
    activeGlide = true
    place.flushLater()
  }

  /// なめらかな送りが予約済み、または進行中か。
  var isGliding: Bool { isGliding(at: CACurrentMediaTime()) }

  /// 時刻 `t` に、なめらかな送りが予約済み、または進行中か。
  func isGliding(at t: Double) -> Bool {
    hasPendingGlide || place.scroll.isGliding(at: t)
  }

  /// なめらかな送りが着地・中断・取り消しで終わったなら、載せる側へ 1 回だけ知らせる。
  func notifyGlideEndedIfNeeded(at t: Double = CACurrentMediaTime()) {
    guard activeGlide, !isGliding(at: t) else { return }
    activeGlide = false
    delegate?.stackDidEndGlide(self)
  }

  /// 出す前の、並びに置いた位置の実効値。なめらかな送りの目的地なら、最新の区画の上端と `offset` から常に計算する。
  var resolvedPendingPosition: SIMD2<Double>? {
    switch pendingPosition {
    case nil:
      return nil
    case .instant(let p):
      return p
    case .glide(let pending):
      guard let index = indexByID[pending.id] else { return nil }
      return SIMD2(pending.x, geometry.top(index) + pending.offset)
    }
  }

  /// 出す前の、なめらかな送りの頼みがあるか。
  var hasPendingGlide: Bool {
    if case .glide = pendingPosition { return true }
    return false
  }

  /// 出す前の、一瞬の位置置きがあるか。
  var hasPendingInstantPosition: Bool {
    if case .instant = pendingPosition { return true }
    return false
  }

  /// なめらかに送っている間に、範囲に収めた目的地の縦の位置か見えている先頭のずらし `shift` が変わっていれば、新しい縦の
  /// 目的地を返す（動きの続きとして縦の目的地だけを替える）。着いたか止まったか、区画が列から消えたなら、目的地を捨てる。
  func retargetGlide(shift: Double, limits: LimitsUpdate, at t: Double) -> Double? {
    guard resolvedPendingPosition == nil, let target = glideTarget else { return nil }
    guard place.scroll.isGliding(at: t), let index = indexByID[target.id] else {
      glideTarget = nil
      return nil
    }
    let nextY = limits.clampY(geometry.top(index) + target.offset)
    guard nextY != target.committedY || shift != 0 else { return nil }
    glideTarget = GlideTarget(id: target.id, offset: target.offset, committedY: nextY)
    return nextY
  }

  /// 着いたか止まったか、区画が列から消えたなめらかな送りの目的地を捨てる。
  func pruneGlideTarget(at t: Double) {
    guard let target = glideTarget else { return }
    if !place.scroll.isGliding(at: t) || indexByID[target.id] == nil { glideTarget = nil }
  }

  /// 進行中および出す前のなめらかな送りを今の位置で止める。
  func stopGlide() {
    let now = CACurrentMediaTime()
    let hadPending = hasPendingGlide
    if hadPending { pendingPosition = nil }
    glideTarget = nil
    let stopped = place.scroll.stopGlide(at: now)
    if stopped || hadPending {
      if stopped { place.wake() }
      for surface in mounted { surface.refreshViewport() }
      refreshSections()
    }
    notifyGlideEndedIfNeeded(at: now)
  }

  /// 載っている面 `surface` から見た今の位置と範囲——縦の位置は並びの位置から区画の上端を引いたもの（面の範囲に収めない。
  /// 面が見えている範囲より下に在れば負）、横の位置は並びの横の位置（折り返す面は 0）、範囲は面自身の範囲（見えている大きさは
  /// 面の本文の幅と、並びの高さから帯の高さを引いた高さ）。俯瞰を描く面の範囲は、横の範囲の端が並びと同じになる最も長い
  /// 行の幅も持つ。出す前の、並びの範囲・見えている先頭を保つずらし・置いた位置（`applyingPendingPlace` が真のとき。取引の
  /// 中で面が置いた位置を含む）を当てた値。
  func scrollState(of surface: MetalTextSurface, at t: Double, applyingPendingPlace: Bool = true)
    -> (position: SIMD2<Double>, limits: ScrollPhysics.Limits)
  {
    let (shown, top) = shownState(
      of: surface, at: t, applyingPendingPlace: applyingPendingPlace)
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
    let (shown, top) = shownState(of: surface, at: t, applyingPendingPlace: true)
    return shown.limits.clampedY(shown.position) - top
  }

  /// 今見せている並びの位置と並びの範囲（出す前の、並びの範囲・見えている先頭を保つずらし・置いた位置——取引の中で面
  /// `surface` が置いた位置を含む——を当てた値）と、面の区画の上端。
  private func shownState(
    of surface: MetalTextSurface, at t: Double, applyingPendingPlace: Bool
  ) -> (shown: (position: SIMD2<Double>, limits: ScrollPhysics.Limits), top: Double) {
    let top = top(of: surface) ?? 0
    let pending = applyingPendingPlace ? resolvedPendingPosition : nil
    var placed = pending
    if let request = surface.transaction?.scrollTo, !request.isEmpty {
      let now = place.scroll.peek(
        at: t, shift: anchorShift(at: t), limits: limits(), place: pending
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
    if let glide, let index {
      placeGlide(PendingGlide(x: p.x, id: sections[index].id, offset: p.y, glide: glide))
    } else {
      placePosition(SIMD2(p.x, p.y + top))
    }
  }

  /// 出す前の一瞬の置いた位置を、縦に `dy` ずらす（置いた後に、宛先の区画の基準面の見えている先頭の所が縦の並びの変化で
  /// 動いた）。
  func shiftPendingPosition(
    by dy: Double, from surface: MetalTextSurface, beforeHeight: Double
  ) {
    guard case .instant(var position) = pendingPosition,
      let index = indexBySurface[ObjectIdentifier(surface)],
      sections[index].anchorSurface === surface
    else { return }
    let top = geometry.top(index)
    guard position.y >= top,
      index == sections.count - 1 || position.y < top + sections[index].band + beforeHeight
    else { return }
    position.y += dy
    pendingPosition = .instant(position)
  }

  /// 載っている面 `surface` の縦の並びが変わった——なめらかな送りの目的地がこの面の区画の内部（`offset > 0`）にあり、
  /// この面がその区画の基準面なら、`offset` の位置の移動量 `shift(offset)` だけ目的地を追従させる。
  func shiftGlideOffset(from surface: MetalTextSurface, shift: (Double) -> Double) {
    guard let index = indexBySurface[ObjectIdentifier(surface)],
      sections[index].anchorSurface === surface
    else { return }
    let id = sections[index].id
    if case .glide(var pending) = pendingPosition, pending.id == id, pending.offset > 0 {
      pending.offset = max(0, pending.offset + shift(pending.offset))
      pendingPosition = .glide(pending)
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
      at: t, shift: anchorShift(at: t), limits: limits(), place: resolvedPendingPosition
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

  var verticalPosition: CGFloat { CGFloat(shownPosition.y) }

  func scroll(toX x: CGFloat) {
    placePosition(SIMD2(Double(x), shownPosition.y))
  }

  /// 現在の縦スクロール位置へ `deltaY`（pt）を加え、現在の範囲（`0...max(0, lastTop)`）へ収めて同一取引の `flush` に載せる。
  /// 未反映の置いた位置があればそのまま起点に使い（古い `ScrollBox` の範囲によるクランプを避ける）、無ければ今の範囲を当てずに
  /// 確定済み位置とずらしから起点を読む。
  func adjustScroll(by deltaY: CGFloat) {
    guard deltaY != 0 else { return }
    let t = CACurrentMediaTime()
    let currentLimits = limits()
    let base =
      resolvedPendingPosition
      ?? place.scroll.peek(at: t, shift: anchorShift(at: t), limits: nil, place: nil).position
    let nextY = currentLimits.clampY(base.y + Double(deltaY))
    placePosition(SIMD2(base.x, nextY))
  }

  func viewY(of row: NumberSelectRow, group: Int, in surface: any TextSurface) -> CGFloat? {
    guard let metal = surface as? MetalTextSurface,
      let index = indexBySurface[ObjectIdentifier(metal)],
      let contentY = metal.contentTop(of: row, group: group)
    else { return nil }
    return CGFloat(geometry.top(index) + sections[index].band + contentY - shownPosition.y)
  }

  private func scrollBy(_ dy: Double) {
    let now = shownPosition
    placePosition(SIMD2(now.x, limits().clampY(now.y + dy)))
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

/// 並びのつまみ——縦は右端に縦のスクロールバーの幅で、横は下端に横のスクロールバーの高さで（右端の縦のつまみの列を除いた
/// 幅を動く）、並びの見えている大きさに対する比例で置く。横は、横に送る面（折り返さない面）の行が並びの幅を超えるときだけ
/// 出る。
enum StackThumb {
  enum Axis: CaseIterable {
    case vertical, horizontal

    /// この向きのつまみを引いている操作の状態。
    var drag: OverviewInput.Drag {
      switch self {
      case .vertical: .vertical
      case .horizontal: .horizontal
      }
    }

    /// 点のこの向きの座標。
    func coordinate(of point: CGPoint) -> CGFloat {
      switch self {
      case .vertical: point.y
      case .horizontal: point.x
      }
    }
  }

  /// 大きさ `size` の並びの、向き `axis` のつまみ（その向きにスクロールできなければ nil）。`thickness` は縦のつまみの幅と
  /// 横のつまみの高さ、`position` は並びの位置、`maximum` は位置の上限。
  static func make(
    _ axis: Axis, size: CGSize, thickness: (vertical: CGFloat, horizontal: CGFloat),
    position: SIMD2<Double>, maximum: SIMD2<Double>
  ) -> (geometry: ScrollbarGeometry, rect: CGRect)? {
    let (visible, track, limit, at, across) =
      switch axis {
      case .vertical:
        (size.height, size.height, maximum.y, position.y, thickness.vertical)
      case .horizontal:
        (size.width, size.width - thickness.vertical, maximum.x, position.x, thickness.horizontal)
      }
    guard limit > 0, visible > 0, track > 0, across > 0 else { return nil }
    let geometry = ScrollbarGeometry(
      visible: visible, total: CGFloat(limit) + visible,
      position: CGFloat(min(max(0, at), limit)), trackLength: track)
    guard geometry.isNeeded else { return nil }
    let rect =
      switch axis {
      case .vertical:
        CGRect(
          x: size.width - across, y: geometry.sliderPosition, width: across,
          height: geometry.sliderLength)
      case .horizontal:
        CGRect(
          x: geometry.sliderPosition, y: size.height - across, width: geometry.sliderLength,
          height: across)
      }
    return (geometry, rect)
  }
}
