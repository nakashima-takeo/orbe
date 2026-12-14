import AppKit
import OrbeEditorCore
import os
import simd

/// スクロールの出来事 1 つ（main が `NSEvent` から写した値）。量は `scrollingDelta` のまま（正は本文が下・右へ動く向き）。
struct ScrollInput: Sendable {
  enum Phase: Sendable {
    case none, mayBegin, began, changed, ended, cancelled
  }

  var timestamp: Double
  var delta: SIMD2<Double>
  /// トラックパッドなど、画素単位の量を持つ出来事か（マウスのホイールは行単位で false）。
  var precise: Bool
  var phase: Phase
  var momentum: Phase

  init(
    timestamp: Double, delta: SIMD2<Double>, precise: Bool, phase: Phase = .none,
    momentum: Phase = .none
  ) {
    self.timestamp = timestamp
    self.delta = delta
    self.precise = precise
    self.phase = phase
    self.momentum = momentum
  }

  @MainActor
  init(_ event: NSEvent) {
    self.init(
      timestamp: event.timestamp,
      delta: SIMD2(Double(event.scrollingDeltaX), Double(event.scrollingDeltaY)),
      precise: event.hasPreciseScrollingDeltas, phase: Phase(event.phase),
      momentum: Phase(event.momentumPhase))
  }
}

extension ScrollInput.Phase {
  init(_ phase: NSEvent.Phase) {
    switch phase {
    case let p where p.contains(.mayBegin): self = .mayBegin
    case let p where p.contains(.began): self = .began
    case let p where p.contains(.changed): self = .changed
    case let p where p.contains(.ended): self = .ended
    case let p where p.contains(.cancelled): self = .cancelled
    default: self = .none
    }
  }
}

/// スクロールの規則（値型の純粋な状態機械）。位置は本文の左上からのずれ（pt）。
///
/// - 指の出来事（トラックパッド）の量は 1 倍でその場で位置に足す。OS の momentum の出来事も同じ経路を通り、補間・予測・
///   自前の慣性は持たない。
/// - 動かす軸は、120ms で減衰する縦横の量の累積の大きい方だけ（主でない軸の量は捨てる）。
/// - 端の外へ向かう量は、端を越えた分だけ 1/20 に縮めて当てる。端へ向かう量は縮めない（伸ばした後に戻す指はそのまま
///   効く。AppKit・WebKit と同じ）。指を離したとき端を越えていれば、そこから端へ戻る。OS の momentum が端を
///   越えたら、その時点で戻り始め、残りの momentum は次に指で動かし始める（began）まで捨てる（指を置いただけ
///   〔mayBegin〕では解かない。WebKit・AppKit の形）。戻りは端からのずれ `x0` と戻り始めの速さ `v`（指を離したときは
///   0）から `x(τ) = (x0 + 0.31·v·τ)·e^(−τ/0.08)`（AppKit と同じ式）。戻りの途中に指が触れたらそこで止まり、新しく
///   指で動かせばその位置から動く。
/// - マウスのホイールは 1 目盛り（量 1）を 10pt として、その場で当てる（NSScrollView の行送りと同じ）。
/// - main がなめらかに置いた位置へは、時間で進む動きで送る（決まりは `ScrollMotion`）。指の出来事・ホイール・その場で
///   置く位置が来たら、そこで止まる。
struct ScrollPhysics: Sendable {
  /// 範囲を決める値。縦は最後の項目（最後の文書の行か、最終行の後の差し込み）の終わりの 1 行が最上段に来るまで、横は見たこと
  /// のある最も長い行の右端から 5 桁先まで。
  struct Limits: Equatable, Sendable {
    /// 縦のスクロールの端（縦の並び `RowLayout.lastTop`）。
    var lastTop: Double = 0
    var lineHeight: Double = 1
    /// 本文の見えている大きさ（行番号の列と上端の余白を除く）。
    var viewport = SIMD2<Double>(0, 0)
    /// 見たことのある最も長い行の幅（組版した行から伸びるだけ）。
    var longestLine: Double = 0
    /// 1 桁の幅。
    var cell: Double = 7
    /// 行を折り返している（横の範囲を持たない）。
    var wraps = false

    /// 範囲の端。
    var maximum: SIMD2<Double> {
      SIMD2(
        wraps ? 0 : max(0, longestLine + ScrollPhysics.trailingColumns * cell - viewport.x),
        max(0, lastTop))
    }

    /// 位置 `position` の縦を端に収めたもの（俯瞰と見えている範囲は、端を越えて見せている間も端の位置を表す）。
    func clampedY(_ position: SIMD2<Double>) -> Double {
      min(max(0, position.y), maximum.y)
    }

    /// 位置 `position` で先頭に見えている所と見えている高さ（どちらも表示の単位）——俯瞰の式の入力。
    func viewportLines(at position: SIMD2<Double>, rows: RowLayout, lineCount: Int) -> (
      first: CGFloat, visible: CGFloat
    ) {
      let first = rows.firstUnit(atY: clampedY(position), lineCount: lineCount)
      return (CGFloat(first), CGFloat(viewport.y / lineHeight))
    }
  }

  static let stiffness = 20.0
  static let returnTime = 0.08
  /// 戻りの式の速さの項の係数。
  static let returnVelocity = 0.31
  static let axisDecay = 0.12
  static let wheelStep = 10.0
  static let trailingColumns = 5.0
  /// 戻りを端に揃えて終える近さ（pt）。
  private static let settleDistance = 0.1

  private enum Mode: Sendable {
    case idle
    /// 指が触れている（または OS の momentum が続いている）。
    case tracking
    /// 端へ戻っている。`from` は戻り始めの見えている位置、`velocity` はその時の速さ（pt/秒）、`start` はその時刻。
    case returning(from: SIMD2<Double>, velocity: SIMD2<Double>, start: Double)
    /// 目的地 `to` へ送っている。`from` は始まりの位置（手前まで寄せた後）、`start` は始まりの時刻。
    case gliding(from: SIMD2<Double>, to: SIMD2<Double>, start: Double, glide: ScrollGlide)
  }

  var limits = Limits()
  private var mode = Mode.idle
  /// idle・tracking のときの見えている位置。
  private var position = SIMD2<Double>(0, 0)
  private var axis = SIMD2<Double>(0, 0)
  private var lastEventTime: Double?
  /// 最後に当てた出来事から見た動く速さ（pt/秒）。
  private var velocity = SIMD2<Double>(0, 0)
  /// momentum が端を越えたか、端の外で指を離した。次に指で動かし始める（began）まで momentum の出来事を捨てる。
  private var ignoresMomentum = false

  var maximum: SIMD2<Double> { limits.maximum }

  /// 端へ戻っている途中か。
  var isReturning: Bool {
    if case .returning = mode { return true }
    return false
  }

  /// 描画スレッドだけが進める動き（端への戻り・目的地へ送る動き）の途中か。
  var isAdvancing: Bool {
    switch mode {
    case .returning, .gliding: true
    case .idle, .tracking: false
    }
  }

  /// 時刻 `t` に、目的地へ送っている途中か。
  func isGliding(at t: Double) -> Bool {
    guard case .gliding(_, _, let start, let glide) = mode else { return false }
    return t - start < glide.duration
  }

  /// 指が触れているか、端へ戻っている途中か。
  var isActive: Bool {
    if case .idle = mode { return false }
    return true
  }

  /// 時刻 `t` に見せる位置。
  func shown(at t: Double) -> SIMD2<Double> {
    switch mode {
    case .idle, .tracking:
      return position
    case .returning(let from, let velocity, let start):
      let tau = max(0, t - start)
      var p = from
      for a in 0..<2 {
        guard let edge = edge(of: from[a], axis: a) else { continue }
        p[a] =
          edge + (from[a] - edge + Self.returnVelocity * velocity[a] * tau)
          * exp(-tau / Self.returnTime)
      }
      return p
    case .gliding(let from, let to, let start, let glide):
      let fraction = glide.duration > 0 ? (t - start) / glide.duration : 1
      return from + (to - from) * glide.progress(at: fraction)
    }
  }

  /// 戻りが済んでいれば端に揃えて止め、送る動きが済んでいれば目的地で止める。
  mutating func settle(at t: Double) {
    if case .gliding(_, let to, let start, let glide) = mode {
      if t - start >= glide.duration {
        position = clamp(to)
        mode = .idle
      }
      return
    }
    guard case .returning(let from, _, let start) = mode else { return }
    let tau = t - start
    guard tau > Self.returnTime else { return }
    let p = shown(at: t)
    let done = (0..<2).allSatisfy { a in
      edge(of: from[a], axis: a).map { abs(p[a] - $0) < Self.settleDistance } ?? true
    }
    if done {
      position = clamp(p)
      mode = .idle
    }
  }

  /// 出来事を当てる。見えている位置が変わりうるなら true。
  @discardableResult
  mutating func apply(_ input: ScrollInput) -> Bool {
    let t = input.timestamp
    if input.momentum != .none {
      guard !ignoresMomentum else { return false }
      switch input.momentum {
      case .began, .changed:
        let stopped = isAdvancing
        if case .tracking = mode {} else { startTracking(at: t) }
        guard drag(input) else { return stopped }
        if edge(of: position.x, axis: 0) != nil || edge(of: position.y, axis: 1) != nil {
          startReturning(at: t, velocity: velocity)
        }
        return true
      case .ended, .cancelled:
        return release(at: t)
      case .none, .mayBegin:
        return false
      }
    }
    guard input.precise else {
      place(shown(at: t) - input.delta * Self.wheelStep)
      return true
    }
    switch input.phase {
    case .mayBegin:
      guard isAdvancing else { return false }
      startTracking(at: t)
      return true
    case .began:
      let stopped = isAdvancing
      ignoresMomentum = false
      startTracking(at: t)
      return drag(input) || stopped
    case .changed:
      let stopped = isAdvancing
      if case .tracking = mode {} else { startTracking(at: t) }
      return drag(input) || stopped
    case .ended, .cancelled:
      return release(at: t)
    case .none:
      place(shown(at: t) - input.delta)
      return true
    }
  }

  /// その場で位置を置く（main の操作・ホイール）。範囲に収め、戻りと送る動きを打ち切る。
  mutating func place(_ p: SIMD2<Double>) {
    position = clamp(p)
    mode = .idle
  }

  /// 目的地 `p`（範囲に収める）へ、時刻 `t` から動き `glide` で送る。送っている途中なら、始まりの時刻と始まりの位置を保って
  /// 目的地だけを替える。新しく送り始めるときは、縦の距離が見えている高さより遠ければ、目的地から見えている高さだけ手前を
  /// 始まりの位置にする。時間が 0 なら、その場で置く。
  mutating func glide(to p: SIMD2<Double>, _ glide: ScrollGlide, at t: Double) {
    let target = clamp(p)
    if case .gliding(let from, _, let start, let current) = mode, t - start < current.duration {
      mode = .gliding(from: from, to: target, start: start, glide: current)
      return
    }
    guard glide.duration > 0 else { return place(target) }
    var from = shown(at: t)
    let reach = limits.viewport.y
    if reach > 0, abs(target.y - from.y) > reach {
      from.y = target.y - (target.y > from.y ? reach : -reach)
    }
    position = from
    mode = .gliding(from: from, to: target, start: t, glide: glide)
  }

  /// 送っている途中なら、時刻 `t` の位置で止める（止めたら true）。
  @discardableResult
  mutating func stopGlide(at t: Double) -> Bool {
    guard case .gliding = mode else { return false }
    position = clamp(shown(at: t))
    mode = .idle
    return true
  }

  /// 送っている途中の、縦の目的地だけを `y`（範囲に収める）へ替える（横の位置・始まりの時刻・始まりの位置は保つ）。
  /// 送り中なら適用して true、既に送り中でなければ false を返す。
  @discardableResult
  mutating func retargetGlide(toY y: Double) -> Bool {
    guard case .gliding(let from, var to, let start, let glide) = mode else { return false }
    to.y = min(max(0, y), max(0, maximum.y))
    mode = .gliding(from: from, to: to, start: start, glide: glide)
    return true
  }

  /// 横の位置だけを `x`（範囲に収める）にする（描画スレッドの横の寄せ）。送っている途中なら、縦の動きを保って横を置く。
  mutating func placeX(_ x: Double, at t: Double) {
    let clampedX = min(max(0, x), max(0, maximum.x))
    if case .gliding(var from, var to, let start, let glide) = mode {
      from.x = clampedX
      to.x = clampedX
      mode = .gliding(from: from, to: to, start: start, glide: glide)
      return
    }
    var p = shown(at: t)
    p.x = clampedX
    place(p)
  }

  /// 縦の位置を `dy` だけずらす（縦の並びが見えている所より上で変わった）。追っている間・止まっている間は位置を、戻って
  /// いる間は戻りの起点を、送っている間は始まりの位置と目的地を動かし、動きの状態は保つ。端には収めない（弾んでいる最中
  /// でも弾みは続く）。
  mutating func shift(by dy: Double) {
    switch mode {
    case .idle, .tracking:
      position.y += dy
    case .returning(let from, let velocity, let start):
      mode = .returning(from: from + SIMD2(0, dy), velocity: velocity, start: start)
    case .gliding(let from, let to, let start, let glide):
      mode = .gliding(
        from: from + SIMD2(0, dy), to: to + SIMD2(0, dy), start: start, glide: glide)
    }
  }

  /// 範囲が変わった。止まっていれば位置を、送っている途中なら目的地を範囲に収める。
  mutating func setLimits(_ limits: Limits) {
    self.limits = limits
    switch mode {
    case .idle: position = clamp(position)
    case .gliding(let from, let to, let start, let glide):
      mode = .gliding(from: from, to: clamp(to), start: start, glide: glide)
    case .tracking, .returning: break
    }
  }

  private mutating func startTracking(at t: Double) {
    position = shown(at: t)
    axis = .zero
    mode = .tracking
  }

  private mutating func drag(_ input: ScrollInput) -> Bool {
    var d = input.delta
    let elapsed = lastEventTime.map { input.timestamp - $0 }
    if let elapsed { axis *= exp(-max(0, elapsed) / Self.axisDecay) }
    lastEventTime = input.timestamp
    axis += SIMD2(abs(d.x), abs(d.y))
    if axis.y >= axis.x { d.x = 0 } else { d.y = 0 }
    if let elapsed, elapsed > 0 { velocity = -d / elapsed }
    guard d != .zero else { return false }
    for a in 0..<2 { position[a] = moved(position[a], by: -d[a], axis: a) }
    if maximum.x <= 0 { position.x = 0 }
    return true
  }

  /// 指を離した（momentum が終わった）。端を越えていれば、指の速さを持ち越さずに戻り始め、続く momentum を捨てる。
  private mutating func release(at t: Double) -> Bool {
    guard case .tracking = mode else { return false }
    let p = shown(at: t)
    if edge(of: p.x, axis: 0) != nil || edge(of: p.y, axis: 1) != nil {
      startReturning(at: t, velocity: .zero)
    } else {
      position = p
      mode = .idle
    }
    return true
  }

  /// 今見えている位置から端へ戻り始める。速さは端の外へ向かう分だけ持ち越す。
  private mutating func startReturning(at t: Double, velocity v: SIMD2<Double>) {
    let p = shown(at: t)
    var outward = SIMD2<Double>(0, 0)
    for a in 0..<2 {
      guard let e = edge(of: p[a], axis: a), (p[a] - e) * v[a] > 0 else { continue }
      outward[a] = v[a]
    }
    mode = .returning(from: p, velocity: outward, start: t)
    ignoresMomentum = true
  }

  private func clamp(_ p: SIMD2<Double>) -> SIMD2<Double> {
    simd_clamp(p, .zero, simd_max(maximum, .zero))
  }

  /// 端を越えていればその端。
  private func edge(of x: Double, axis a: Int) -> Double? {
    if x < 0 { return 0 }
    if x > maximum[a] { return maximum[a] }
    return nil
  }

  /// 軸 `a` の位置 `x` を `step` だけ動かした位置。端の外へ出ていく分だけ 1/20 に縮める。
  private func moved(_ x: Double, by step: Double, axis a: Int) -> Double {
    let y = x + step
    guard let e = edge(of: y, axis: a), (y - e) * step > 0 else { return y }
    let from = (x - e) * step > 0 ? x : e
    return from + (y - from) / Self.stiffness
  }
}
