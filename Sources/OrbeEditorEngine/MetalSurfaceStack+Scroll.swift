import AppKit
import OrbeEditorCore
import simd

/// 出した区画の列——区画の列を丸ごと置いた版と区画の版・区画の id・見えている先頭を保つずらしに使う面の番号（面を持つ区画
/// だけ。区画の番号で引く）・見せた区画の番号・上端と高さ。
struct CommittedSections {
  let list: Int
  let sections: Int
  let ids: [StackSectionID]
  let anchorSurfaces: [Int: Int]
  let revealed: Int?
  var geometry = CommittedGeometry()
}

/// 出す前の、並びに置いた位置——並びの中の絶対位置か、見せる操作の宛先。
enum PendingPosition: Equatable {
  case absolute(SIMD2<Double>)
  case destination(ScrollDestination)
}

/// 見せる操作の宛先——横の位置と、区画 `id` の上端から `offset` 下の縦の位置と、送る動き（nil なら一瞬で置く）。縦の位置は
/// 出すときに求めるので、置いてから出すまでに上の区画の高さが変わっても、宛先に着く。
struct ScrollDestination: Equatable {
  let x: Double
  let id: StackSectionID
  var offset: Double
  let glide: ScrollGlide?
}

/// 見せた区画——最後に出した見せる操作の宛先の区画と、なめらかに送っている間だけの目的地。忘れるまで、位置を保つ基準に
/// なる（→ `anchor`）。
struct RevealedSection {
  let id: StackSectionID
  var target: GlideTarget?
}

/// なめらかに送っている目的地——見せた区画の上端から `offset` 下の位置と、最後に物理へ渡した縦の位置（範囲に収めた値）。
struct GlideTarget {
  var offset: Double
  var committedY: Double
}

/// 出す前の置いた位置・相対縦補正・進行中のなめらかな送りを、確定時のずらしと範囲へ合成した結果と、出した後の見せた区画。
struct ResolvedScroll {
  var position: SIMD2<Double>?
  var glide: ScrollGlide?
  var retargetGlideY: Double?
  var revealed: RevealedSection?
}

/// 並びの位置——載っている面から見た位置、面が置いた位置、量で動かすキー、位置を保つずらし、見せる操作の宛先。
extension MetalSurfaceStack {
  /// 位置 `p` を一瞬で置く（出す 1 か所が出し、見せた区画を忘れる）。
  func placePosition(_ p: SIMD2<Double>) {
    pendingPosition = .absolute(p)
    pendingScrollDeltaY = 0
    place.flushLater()
  }

  /// 見せる操作の宛先 `destination` を置く（出す 1 か所が出し、宛先の区画を見せた区画にする）。
  func placeDestination(_ destination: ScrollDestination) {
    pendingPosition = .destination(destination)
    pendingScrollDeltaY = 0
    if destination.glide != nil { activeGlide = true }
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

  /// 出す前の置いた位置・相対縦補正量・進行中のなめらかな送りを、確定時のずらし `shift` と範囲 `limits` へ合成する。
  func resolveScroll(at t: Double, shift: Double, limits: LimitsUpdate) -> ResolvedScroll {
    let delta = pendingScrollDeltaY
    switch pendingPosition {
    case .absolute(let p):
      return ResolvedScroll(position: SIMD2(p.x, delta != 0 ? limits.clampY(p.y + delta) : p.y))
    case .destination(let destination):
      if let target = resolvedTarget(
        id: destination.id, offset: destination.offset, delta: delta, limits: limits)
      {
        return ResolvedScroll(
          position: SIMD2(destination.x, target.committedY), glide: destination.glide,
          revealed: RevealedSection(
            id: destination.id, target: destination.glide == nil ? nil : target))
      }
    case nil:
      break
    }
    var revealed = revealed.flatMap { indexByID[$0.id] == nil ? nil : $0 }
    if let id = revealed?.id, let current = revealed?.target, place.scroll.isGliding(at: t),
      let next = resolvedTarget(id: id, offset: current.offset, delta: delta, limits: limits)
    {
      let retarget =
        (next.committedY != current.committedY || shift != 0 || delta != 0)
        ? next.committedY : nil
      revealed?.target = next
      return ResolvedScroll(retargetGlideY: retarget, revealed: revealed)
    }
    revealed?.target = nil
    guard delta != 0 else { return ResolvedScroll(revealed: revealed) }
    let base = place.scroll.peek(at: t, shift: shift, limits: nil, place: nil).position
    return ResolvedScroll(
      position: SIMD2(base.x, limits.clampY(base.y + delta)), revealed: revealed)
  }

  private func resolvedTarget(
    id: StackSectionID, offset: Double, delta: Double, limits: LimitsUpdate
  ) -> GlideTarget? {
    guard let index = indexByID[id] else { return nil }
    let top = geometry.top(index)
    let y = limits.clampY(top + offset + delta)
    return GlideTarget(offset: delta != 0 ? y - top : offset, committedY: y)
  }

  /// 出す前の、なめらかな送りの頼みがあるか。
  var hasPendingGlide: Bool {
    if case .destination(let destination) = pendingPosition { return destination.glide != nil }
    return false
  }

  /// 出す前の置いた位置が、絶対位置か。
  var hasPendingAbsolutePosition: Bool {
    if case .absolute = pendingPosition { return true }
    return false
  }

  /// なめらかに送っている目的地（送っていなければ nil）。
  var glideTarget: GlideTarget? { revealed?.target }

  /// 着いたか止まったなめらかな送りの目的地を捨てる（見せた区画は残す）。
  func pruneGlideTarget(at t: Double) {
    if glideTarget != nil, !place.scroll.isGliding(at: t) { revealed?.target = nil }
  }

  /// 進行中および出す前のなめらかな送りを今の位置で止め、見せた区画を忘れる。止めたか、出す前の送りの頼みを捨てたときだけ、
  /// 位置が変わった後の道を通す（打鍵のたびに呼ばれる）。
  func stopGlide() {
    let now = CACurrentMediaTime()
    let hadPending = hasPendingGlide
    if hadPending { pendingPosition = nil }
    revealed = nil
    let stopped = place.stopGlide(at: now)
    if stopped { place.wake() }
    if stopped || hadPending { place.syncAfterPositionChange() }
    notifyGlideEndedIfNeeded(at: now)
  }

  /// 位置 `p`（載っている面 `surface` の座標）を、並びの範囲に収める。
  func clamp(_ p: SIMD2<Double>, of surface: MetalTextSurface) -> SIMD2<Double> {
    let top = top(of: surface) ?? 0
    let maximum = simd_max(place.scroll.peek(at: CACurrentMediaTime()).limits.maximum, .zero)
    return SIMD2(min(max(0, p.x), maximum.x), min(max(-top, p.y), maximum.y - top))
  }

  /// 載っている面 `surface` が、面の座標で置いた位置 `p` を、並びの位置として置く。
  func place(_ p: SIMD2<Double>, from surface: MetalTextSurface) {
    placePosition(SIMD2(p.x, p.y + (top(of: surface) ?? 0)))
  }

  /// 載っている面 `surface` の範囲を見せる位置 `p`（面の座標）を、面の区画を宛先にして置く（`glide` があれば、そこへなめらかに
  /// 送る）。範囲がもう見えていて動かさないとき（`p` が nil）も、出す前の位置か今の位置を、面の区画の宛先に置き直す（送らずに
  /// 置く。出す前の位置が送る頼みなら送る）——ただし、出す前の位置がこの区画の宛先なら、範囲に収める前の `offset` を失わない
  /// よう、その宛先を残し、すでに送り始めていれば、その目的地へ送り続ける。
  func reveal(at p: SIMD2<Double>?, from surface: MetalTextSurface, glide: ScrollGlide?) {
    guard let index = indexBySurface[ObjectIdentifier(surface)],
      p != nil || pendingPosition != nil || !isGliding
    else { return }
    let id = sectionIDs[index]
    if p == nil, case .destination(let pending) = pendingPosition, pending.id == id { return }
    let glide = p != nil || hasPendingGlide ? glide : nil
    let shown = shownPosition
    let p = p ?? SIMD2(shown.x, shown.y - geometry.top(index))
    placeDestination(ScrollDestination(x: p.x, id: id, offset: p.y, glide: glide))
  }

  /// 出す前の絶対位置を、縦に `dy` ずらす（置いた後に、その位置に掛かる区画の基準面の見えている先頭の所が縦の並びの変化で
  /// 動いた）。
  func shiftPendingPosition(
    by dy: Double, from surface: MetalTextSurface, beforeHeight: Double
  ) {
    guard case .absolute(var position) = pendingPosition,
      let index = indexBySurface[ObjectIdentifier(surface)],
      sections[index].anchorSurface === surface
    else { return }
    let top = geometry.top(index)
    guard position.y >= top,
      index == sections.count - 1 || position.y < top + sections[index].band + beforeHeight
    else { return }
    position.y += dy
    pendingPosition = .absolute(position)
  }

  /// 載っている面 `surface` の縦の並びが変わった——出す前の宛先か、なめらかに送っている目的地がこの面の区画の内部
  /// （`offset > 0`）にあり、この面がその区画の基準面なら、`offset` の位置の移動量 `shift(offset)` だけ追従させる。
  func shiftDestination(from surface: MetalTextSurface, shift: (Double) -> Double) {
    guard let index = indexBySurface[ObjectIdentifier(surface)],
      sections[index].anchorSurface === surface
    else { return }
    let id = sectionIDs[index]
    if case .destination(var pending) = pendingPosition, pending.id == id, pending.offset > 0 {
      pending.offset = max(0, pending.offset + shift(pending.offset))
      pendingPosition = .destination(pending)
    }
    if revealed?.id == id, let offset = glideTarget?.offset, offset > 0 {
      revealed?.target?.offset = max(0, offset + shift(offset))
    }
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

  /// 相対縦スクロール補正量 `deltaY`（pt）を未反映補正として積み、`flush` 時に最終のずらし・範囲・置いた位置へ合成する。
  func adjustScroll(by deltaY: CGFloat) {
    guard deltaY != 0 else { return }
    pendingScrollDeltaY += Double(deltaY)
    place.flushLater()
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

  /// 位置を保つずらし——最後に出した区画の列での基準の区画を、今の列で同じ所に見せる量。基準より上の区画の高さの変化は全部
  /// ずらす。基準は、見せた区画があればその区画で、区画の上端が動いた量だけずらす。見せた区画が無いか、見えている上端に
  /// 掛かっていれば、基準は見えている上端に掛かっていた区画——中身が同じ面なら、その面の「見えている先頭の行を保つずらし」だけ
  /// ずらし（左右の面は右の面のずらし）、それ以外なら区画の頭からの距離を保つ（区画が縮んで距離が高さを超えたら、区画の
  /// 下端）。その区画が列から消えたら、すぐ後ろに在った区画（無ければすぐ前）の頭を上端に置く。
  func anchorShift(at t: Double) -> Double {
    anchor(at: t, geometry: geometry).shift
  }

  var anchorSection: AnyHashable? {
    let revealed = resolveScroll(at: CACurrentMediaTime(), shift: 0, limits: limits()).revealed
    return revealed?.id.id ?? visibleSections.first
  }

  /// 出した——今の区画の列と上端と高さと見せた区画を、位置を保つずらしの起点として覚える（区画の id は列の id をそのまま
  /// 覚え、基準の面は区画が変わったときだけ集め直す）。
  func commitSections() {
    _ = geometry
    let anchors =
      committed.flatMap { $0.sections == sectionsRevision ? $0.anchorSurfaces : nil }
      ?? committedAnchorSurfaces()
    committed = CommittedSections(
      list: listRevision, sections: sectionsRevision, ids: sectionIDs, anchorSurfaces: anchors,
      revealed: revealed.flatMap { indexByID[$0.id] })
  }

  /// 面を持つ区画の、見えている先頭を保つずらしに使う面の番号（区画の番号で引く）。
  private func committedAnchorSurfaces() -> [Int: Int] {
    var anchors: [Int: Int] = [:]
    for surface in mounted {
      guard let index = indexBySurface[ObjectIdentifier(surface)],
        sections[index].anchorSurface === surface
      else { continue }
      anchors[index] = surface.id
    }
    return anchors
  }

  /// 区画の上端と高さ `now` での位置を保つずらしと、そのずらしに「見えている先頭の行を保つずらし」を足した面（足して
  /// いなければ nil）。
  func anchor(at t: Double, geometry now: StackGeometry) -> (
    shift: Double, surface: MetalTextSurface?
  ) {
    guard let committed, !committed.ids.isEmpty else { return (0, nil) }
    let y = place.scroll.peek(at: t, shift: 0, limits: nil, place: nil).position.y
    let old = committed.geometry
    let anchor = min(old.section(at: y, now: now), committed.ids.count - 1)
    if let previous = committed.revealed, previous != anchor,
      let index = revealed.flatMap({ indexByID[$0.id] })
    {
      return (now.top(index) - old.top(previous, now: now), nil)
    }
    let same = committed.list == listRevision ? anchor : indexByID[committed.ids[anchor]]
    if let index = same {
      let offset = y - old.top(anchor, now: now)
      if let surface = sections[index].anchorSurface,
        committed.anchorSurfaces[anchor] == surface.id
      {
        return (now.top(index) + offset + surface.pending.shift - y, surface)
      }
      return (now.top(index) + min(offset, now.height(of: index)) - y, nil)
    }
    let after = committed.ids[(anchor + 1)...].lazy.compactMap { self.indexByID[$0] }.first
    let before = committed.ids[..<anchor].reversed().lazy.compactMap { self.indexByID[$0] }.first
    return (((after ?? before).map { now.top($0) } ?? 0) - y, nil)
  }
}
