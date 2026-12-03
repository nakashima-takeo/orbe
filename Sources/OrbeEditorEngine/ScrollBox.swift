import AppKit
import os
import simd

/// スクロールの状態の箱（置き場 1 つの口）。main が出来事を書き、描画スレッドがコマの時刻で位置を読む。鍵の中では値の読み書き
/// だけをする。
///
/// 面の出す 1 か所が置く位置と範囲には、描く材料の箱の版を添える。箱は、版 V を置く直前に見せていた位置と範囲を「V より
/// 前の材料に組む位置」として版ごとに残し、描画スレッドは引き取った材料の版に組む位置を描く——材料を引き取ってから位置を
/// 読むまでに次の版が置かれても、引き取った版の位置で描く（新しい本文に古い位置・古い本文に新しい位置のコマを出さない）。
/// 指の出来事は版を添えずにその場で当てる（いちばん新しい版の材料に組む位置が動く）。
final class ScrollBox: Sendable {
  /// 描画スレッドがコマの時刻で読んだもの。
  struct Frame: Sendable {
    var position: SIMD2<Double>
    /// その位置の範囲（見せ続けている前の位置には、そのときの範囲）。
    var limits: ScrollPhysics.Limits
    /// 描画スレッドだけが進める動き（戻り）の途中か。
    var returning: Bool
    /// このコマで初めて入った指の出来事の時刻。
    var events: [Double]
    var gesture: Int
    var revision: Int
  }

  /// 出す 1 か所が 1 回で置くもの（→ `commit`）。
  struct Commit {
    /// この出し方で書く材料の版（材料を書かないなら nil）。位置か範囲が変われば、この版より前の材料に組む位置として前の
    /// 位置を残す。
    var material: Int?
    var remeasure: Int?
    var shift: Double = 0
    var limits: LimitsUpdate?
    var position: SIMD2<Double>?
  }

  private let state = OSAllocatedUnfairLock(initialState: ScrollState())

  private func with<T: Sendable>(_ body: @Sendable (inout ScrollState) -> T) -> T {
    state.withLock { body(&$0) }
  }

  /// 出す 1 か所の置くものを 1 回で置く。
  func commit(_ commit: Commit) {
    with { $0.commit(commit) }
  }

  // MARK: - main

  /// 出来事を当てる。見えている位置が変わりうるなら true。
  func apply(_ input: ScrollInput) -> Bool {
    with { s in
      if input.phase == .began { s.gesture += 1 }
      guard s.physics.apply(input) else { return false }
      s.revision += 1
      if input.precise, input.phase != .mayBegin { s.pendingEvents.append(input.timestamp) }
      return true
    }
  }

  /// まだ当てていないずらし `shift`・範囲 `update`・位置 `place` を当てたときに見せる位置と範囲（箱は書き換えない。main の
  /// 読み取り）。
  func peek(at t: Double, shift: Double, limits update: LimitsUpdate?, place: SIMD2<Double>?) -> (
    position: SIMD2<Double>, limits: ScrollPhysics.Limits
  ) {
    with { s in
      var copy = s
      if shift != 0 { copy.physics.shift(by: shift) }
      update?.apply(to: &copy.limits)
      copy.syncLimits()
      if let place { copy.physics.place(place) }
      return (copy.physics.shown(at: t), copy.limits)
    }
  }

  // MARK: - 描画スレッド

  /// 描画スレッドが版 `material` の材料を引き取った。それ以前の版に組む位置はもう要らない（後のコマはこれより新しい材料を
  /// 引き取る）。
  func taken(material: Int) {
    with { s in s.pairs.removeAll { $0.version <= material } }
  }

  /// 描画スレッドが、取引の頼んだ区間を組んだ行の x（`x`）が横に見えるところまで最小限動かす。`lineWidth` はその行の幅
  /// で、範囲を伸ばす（縮めない）。位置か範囲が変わったら true。
  func reveal(_ x: ClosedRange<Double>, lineWidth: Double) -> Bool {
    with { s in
      let widened = lineWidth > s.limits.longestLine
      if widened {
        s.limits.longestLine = lineWidth
        s.syncLimits()
      }
      let area = s.limits.viewport.x
      var p = s.physics.shown(at: CACurrentMediaTime())
      let before = p.x
      if x.lowerBound < p.x || x.upperBound - x.lowerBound > area {
        p.x = x.lowerBound
      } else if x.upperBound > p.x + area {
        p.x = x.upperBound - area
      }
      let moved = p.x != before
      if moved { s.physics.place(p) }
      guard widened || moved else { return false }
      s.moved()
      return true
    }
  }

  /// 描画スレッドが、版 `version` の写しを描いたコマで組んだ行の最も長い幅を知らせる。測り直しを待っていればその幅に
  /// 置き直し（範囲に収める）、そうでなければ伸ばすだけ。範囲が変わったら true。初めての測定と測り直しで範囲が変われば、
  /// 基準の取り直しとして数える（`baselines`）。
  func measured(longestLine width: Double, version: Int?) -> Bool {
    with { s in
      var limits = s.limits
      var baseline = s.unmeasured
      s.unmeasured = false
      if let from = s.remeasureFrom, let version, version >= from {
        limits.longestLine = width
        s.remeasureFrom = nil
        baseline = true
      } else if width > limits.longestLine {
        limits.longestLine = width
      }
      guard limits != s.limits else { return false }
      s.limits = limits
      if baseline { s.baselines += 1 }
      s.syncLimits()
      s.moved()
      return true
    }
  }

  /// 横の範囲の基準を取り直した測定（測る前から初めて測った・本文を丸ごと置き換えて測り直した）の回数。増えたコマの横の
  /// 範囲の変化は、操作によるスクロールの状態の変化ではない（つまみを出さない）。
  var baselines: Int { with { $0.baselines } }

  /// 描画スレッドがコマの時刻で読む。`material` はこのコマで描く材料の版。このコマで初めて入った出来事を引き取る。
  func frame(at t: Double, material: Int) -> Frame {
    with { s in
      s.physics.settle(at: t)
      let events = s.pendingEvents
      s.pendingEvents.removeAll(keepingCapacity: true)
      s.pairs.removeAll { $0.version <= material }
      let (position, limits) =
        s.pairs.first.map { ($0.position, $0.limits) } ?? (s.physics.shown(at: t), s.limits)
      return Frame(
        position: position, limits: limits, returning: s.physics.isReturning, events: events,
        gesture: s.gesture, revision: s.revision)
    }
  }

  /// 出来事を引き取らずに、今の位置を読む（撮影）。
  func peek(at t: Double) -> (position: SIMD2<Double>, limits: ScrollPhysics.Limits) {
    with { s in (s.physics.shown(at: t), s.limits) }
  }

  /// 描くものが変わったかを、出来事を引き取らずに見る。
  var revision: Int { with { $0.revision } }
}
