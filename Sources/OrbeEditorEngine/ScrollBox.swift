import AppKit
import OrbeEditorCore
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
    /// 描画スレッドだけが進める動き（端への戻り・目的地へ送る動き）の途中か。
    var advancing: Bool
    /// このコマで描画スレッドだけが進める動きが着地して止まったか。
    var settled = false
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
    /// 位置 `position` へなめらかに送る動き（nil ならその場で置く）。
    var glide: ScrollGlide?
    /// 送っている途中の縦の目的地だけを差し替える位置（`position` が nil のときだけ効く）。
    var retargetGlideY: Double?
  }

  private let state = OSAllocatedUnfairLock(initialState: ScrollState())

  /// 出す 1 か所の置くものを 1 回で置く。
  func commit(_ commit: Commit) {
    state.withLock { $0.commit(commit) }
  }

  // MARK: - main

  /// 出来事を当てる。見えている位置が変わりうるなら true。
  func apply(_ input: ScrollInput) -> Bool {
    state.withLock { s in
      if input.phase == .began { s.gesture += 1 }
      guard s.physics.apply(input) else { return false }
      s.revision += 1
      if input.precise, input.phase != .mayBegin { s.pendingEvents.append(input.timestamp) }
      return true
    }
  }

  /// 目的地へ送っている途中なら、時刻 `t` の位置で止める。止めたら true。
  @discardableResult
  func stopGlide(at t: Double) -> Bool {
    state.withLock { s in
      guard s.physics.stopGlide(at: t) else { return false }
      s.moved()
      return true
    }
  }

  /// まだ当てていないずらし `shift`・範囲 `update`・位置 `place` を当てたときに見せる位置と範囲（箱は書き換えない。main の
  /// 読み取り）。
  func peek(at t: Double, shift: Double, limits update: LimitsUpdate?, place: SIMD2<Double>?) -> (
    position: SIMD2<Double>, limits: ScrollPhysics.Limits
  ) {
    state.withLock { s in
      var copy = s
      if shift != 0 { copy.physics.shift(by: shift) }
      update?.apply(to: &copy.limits)
      copy.syncLimits()
      if let place { copy.physics.place(place) }
      return (copy.physics.shown(at: t), copy.limits)
    }
  }

  // MARK: - 描画スレッド

  /// 描画スレッドが、取引の頼んだ区間を組んだ行の x（`x`）が、横に見えている幅 `area` に見えるところまで最小限動かす。
  /// `lineWidth` は範囲の横の量に直したその行の幅で、範囲を伸ばす（縮めない）。位置か範囲が変わったら true。
  func reveal(_ x: ClosedRange<Double>, lineWidth: Double, area: Double) -> Bool {
    state.withLock { s in
      let widened = lineWidth > s.limits.longestLine
      if widened {
        s.limits.longestLine = lineWidth
        s.syncLimits()
      }
      let now = CACurrentMediaTime()
      let before = s.physics.shown(at: now).x
      var next = before
      if x.lowerBound < next || x.upperBound - x.lowerBound > area {
        next = x.lowerBound
      } else if x.upperBound > next + area {
        next = x.upperBound - area
      }
      let moved = next != before
      if moved { s.physics.placeX(next, at: now) }
      guard widened || moved else { return false }
      s.moved()
      return true
    }
  }

  /// 描画スレッドが、版 `version` の写しを描いたコマで組んだ行の最も長い幅を知らせる。測り直しを待っていればその幅に
  /// 置き直し（範囲に収める）、そうでなければ伸ばすだけ。範囲が変わったら true。初めての測定と測り直しで範囲が変われば、
  /// 基準の取り直しとして数える（`baselines`）。
  func measured(longestLine width: Double, version: Int?) -> Bool {
    state.withLock { s in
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
  var baselines: Int { state.withLock { $0.baselines } }

  /// 描画スレッドがコマの時刻で読む。`material` はこのコマで描く材料の版。このコマで初めて入った出来事を引き取る。
  func frame(at t: Double, material: Int) -> Frame {
    state.withLock { s in
      let wasAdvancing = s.physics.isAdvancing
      s.physics.settle(at: t)
      let settled = wasAdvancing && !s.physics.isAdvancing
      let events = s.pendingEvents
      s.pendingEvents.removeAll(keepingCapacity: true)
      s.pairs.removeAll { $0.version <= material }
      let (position, limits) =
        s.pairs.first.map { ($0.position, $0.limits) } ?? (s.physics.shown(at: t), s.limits)
      return Frame(
        position: position, limits: limits, advancing: s.physics.isAdvancing, settled: settled,
        events: events, gesture: s.gesture, revision: s.revision)
    }
  }

  /// 時刻 `t` に、目的地へ送っている途中か。
  func isGliding(at t: Double) -> Bool {
    state.withLock { $0.physics.isGliding(at: t) }
  }

  /// 出来事を引き取らずに、今の位置を読む（撮影）。
  func peek(at t: Double) -> (position: SIMD2<Double>, limits: ScrollPhysics.Limits) {
    state.withLock { s in (s.physics.shown(at: t), s.limits) }
  }

  /// 描くものが変わったかを、出来事を引き取らずに見る。
  var revision: Int { state.withLock { $0.revision } }
}
