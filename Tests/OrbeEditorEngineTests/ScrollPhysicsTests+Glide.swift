import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 目的地へなめらかに送る動き。壊れると、スレッドへ移るときに位置が飛ぶ・遠い目的地へ何千行もかけて送る・本文の高さが
/// 変わった途中で動きが最初からやり直る・指で触れても止まらない・着いた位置が目的地からずれる。
extension ScrollPhysicsTests {
  /// 240ms・cubic-bezier(0.2, 0, 0, 1) の動き。
  private var glide: ScrollGlide {
    ScrollGlide(duration: 0.24, control1: CGPoint(x: 0.2, y: 0), control2: CGPoint(x: 0, y: 1))
  }

  /// 100 行・行高 18・見えている高さ 300 の物理を、縦の位置 `y` に止めたもの。
  private func resting(at y: Double) -> ScrollPhysics {
    var p = ScrollPhysics()
    p.setLimits(
      ScrollPhysics.Limits(
        lastTop: 99 * 18, lineHeight: 18, viewport: SIMD2(400, 300), longestLine: 1000, cell: 7))
    p.place(SIMD2(0, y))
    return p
  }

  /// 近い目的地へは、今の位置から曲線どおりに進み、時間が経てば目的地で止まる。
  func testGlideMovesAlongTheCurveAndSettlesAtTheTarget() {
    var p = resting(at: 100)
    p.glide(to: SIMD2(0, 300), glide, at: 1.0)
    XCTAssertEqual(p.shown(at: 1.0).y, 100, accuracy: 1e-9, "動き始めは今の位置")
    XCTAssertEqual(
      p.shown(at: 1.12).y, 100 + 200 * glide.progress(at: 0.5), accuracy: 1e-9, "半分の時間の進み")
    XCTAssertTrue(p.isAdvancing)
    XCTAssertTrue(p.isGliding(at: 1.2))
    p.settle(at: 1.25)
    XCTAssertFalse(p.isAdvancing)
    XCTAssertEqual(p.shown(at: 1.3).y, 300, "目的地で止まる")
  }

  /// 見えている高さより遠い目的地へは、目的地から見えている高さだけ手前まで一瞬で寄せてから送る。
  func testFarGlideJumpsToOneScreenBeforeTheTarget() {
    var p = resting(at: 0)
    p.glide(to: SIMD2(0, 1500), glide, at: 1.0)
    XCTAssertEqual(p.shown(at: 1.0).y, 1500 - 300, accuracy: 1e-9)
    var up = resting(at: 1700)
    up.glide(to: SIMD2(0, 100), glide, at: 1.0)
    XCTAssertEqual(up.shown(at: 1.0).y, 100 + 300, accuracy: 1e-9, "上へ送るときは目的地の下から")
  }

  /// 時間が 0 以下の動きはその場で目的地に着地し、範囲外の目的地は端に収める。
  func testGlideClampsTheTargetAndFinishesImmediatelyWhenDurationIsZero() {
    var clamped = resting(at: 100)
    clamped.glide(to: SIMD2(-20, 99_999), glide, at: 1.0)
    clamped.settle(at: 1.3)
    XCTAssertEqual(clamped.shown(at: 1.3), SIMD2(0, clamped.maximum.y))

    var immediate = resting(at: 100)
    let zero = ScrollGlide(
      duration: 0, control1: CGPoint(x: 0.2, y: 0), control2: CGPoint(x: 0, y: 1))
    immediate.glide(to: SIMD2(0, 600), zero, at: 1.0)
    XCTAssertFalse(immediate.isAdvancing)
    XCTAssertEqual(immediate.shown(at: 1.0).y, 600, accuracy: 1e-9)
  }

  /// 送っている途中に目的地が 1 画面以上遠くへ替わっても、始まりの時刻と始まりの位置を保って続き、寄せ直さない。
  func testRetargetingKeepsTheRunningGlide() {
    var p = resting(at: 0)
    p.glide(to: SIMD2(0, 400), glide, at: 1.0)
    XCTAssertEqual(p.shown(at: 1.0).y, 100, accuracy: 1e-9, "前提: 初回は手前 1 画面へ寄る")
    p.glide(to: SIMD2(0, 1700), glide, at: 1.1)
    XCTAssertEqual(
      p.shown(at: 1.12).y, 100 + 1600 * glide.progress(at: 0.5), accuracy: 1e-9,
      "1 画面超先へ替えても始まりの位置 100 と時刻 1.0 のまま寄せ直さない")
    p.settle(at: 1.3)
    XCTAssertEqual(p.shown(at: 1.3).y, 1700)
  }

  /// 送っている途中の縦のずらしは、始まりの位置と目的地の両方を動かす。
  func testShiftMovesTheGlideAndItsTarget() {
    var p = resting(at: 100)
    p.glide(to: SIMD2(0, 300), glide, at: 1.0)
    let before = p.shown(at: 1.1).y
    p.shift(by: 40)
    XCTAssertEqual(p.shown(at: 1.1).y, before + 40, accuracy: 1e-9)
    p.settle(at: 1.3)
    XCTAssertEqual(p.shown(at: 1.3).y, 340)
  }

  /// 指が触れる・ホイール・その場で置く位置で、動きはその場で止まる。横の寄せは縦の動きを止めない。
  func testInputStopsTheGlideButHorizontalRevealKeepsIt() {
    var touched = resting(at: 100)
    touched.glide(to: SIMD2(0, 300), glide, at: 1.0)
    let mid = touched.shown(at: 1.1).y
    XCTAssertTrue(
      touched.apply(ScrollInput(timestamp: 1.1, delta: .zero, precise: true, phase: .mayBegin)))
    XCTAssertFalse(touched.isGliding(at: 1.15))
    XCTAssertEqual(touched.shown(at: 1.5).y, mid, accuracy: 1e-9, "触れた位置で止まる")

    var wheeled = resting(at: 100)
    wheeled.glide(to: SIMD2(0, 300), glide, at: 1.0)
    let wheelMid = wheeled.shown(at: 1.1).y
    XCTAssertTrue(wheeled.apply(ScrollInput(timestamp: 1.1, delta: SIMD2(0, -1), precise: false)))
    XCTAssertFalse(wheeled.isGliding(at: 1.15))
    XCTAssertEqual(wheeled.shown(at: 1.5).y, wheelMid + ScrollPhysics.wheelStep, accuracy: 1e-9)

    var placed = resting(at: 100)
    placed.glide(to: SIMD2(0, 300), glide, at: 1.0)
    placed.place(SIMD2(0, 180))
    XCTAssertFalse(placed.isAdvancing)
    XCTAssertEqual(placed.shown(at: 1.5).y, 180, accuracy: 1e-9)

    var sideways = resting(at: 100)
    sideways.glide(to: SIMD2(0, 300), glide, at: 1.0)
    sideways.placeX(50, at: 1.05)
    XCTAssertTrue(sideways.isGliding(at: 1.1))
    sideways.settle(at: 1.3)
    XCTAssertEqual(sideways.shown(at: 1.3), SIMD2(50, 300))
  }

  /// 移動量 0 のトラックパッド開始（`began`）でも送りを止めた変化を true で返し、呼び手が目的地破棄と再描画を行える。
  func testTrackpadBeganWithZeroDeltaStopsTheGlideAndReportsAChange() {
    var p = resting(at: 100)
    p.glide(to: SIMD2(0, 300), glide, at: 1.0)
    let changed = p.apply(
      ScrollInput(timestamp: 1.1, delta: .zero, precise: true, phase: .began))
    XCTAssertFalse(p.isGliding(at: 1.15), "送りは止まる")
    XCTAssertTrue(changed, "送りを止めた以上、状態変化ありとして true を返す")
  }

  /// 曲線は端で 0 と 1、制御点どおり始めに速く終わりに遅い（ease-out 寄り）。
  func testGlideProgressFollowsTheCubicBezier() {
    XCTAssertEqual(glide.progress(at: 0), 0)
    XCTAssertEqual(glide.progress(at: 1), 1)
    XCTAssertGreaterThan(glide.progress(at: 0.5), 0.8)
    let linear = ScrollGlide(
      duration: 1, control1: CGPoint(x: 1.0 / 3, y: 1.0 / 3),
      control2: CGPoint(x: 2.0 / 3, y: 2.0 / 3))
    XCTAssertEqual(linear.progress(at: 0.3), 0.3, accuracy: 1e-6)
  }

  /// 送っている途中に範囲が縮むと目的地も新しい範囲に収まり、オーバーシュートして着地時に跳ね戻らない。
  func testShrinkingLimitsClampsTheRunningGlideTarget() {
    var p = resting(at: 1400)
    p.glide(to: SIMD2(0, p.maximum.y), glide, at: 1.0)
    var smaller = p.limits
    smaller.lastTop = 1500
    p.setLimits(smaller)
    XCTAssertLessThanOrEqual(p.shown(at: 1.12).y, 1500, "途中位置が新しい上限を越えない")
    p.settle(at: 1.3)
    XCTAssertEqual(p.shown(at: 1.3).y, 1500, accuracy: 1e-9, "新しい上限に着地する")
  }

  /// `stopGlide(at:)` は送っている途中だけその時刻の位置で止めて true を返し、待機中・端への戻り中は変えない。
  func testStopGlideHaltsOnlyAGlidingMotion() {
    var p = resting(at: 100)
    XCTAssertFalse(p.stopGlide(at: 1.0), "待機中は false")

    var returning = resting(at: 0)
    _ = returning.apply(
      ScrollInput(timestamp: 1.0, delta: SIMD2(0, 100), precise: true, phase: .began))
    _ = returning.apply(
      ScrollInput(timestamp: 1.1, delta: .zero, precise: true, phase: .ended))
    XCTAssertTrue(returning.isReturning, "前提: 端への戻り中")
    XCTAssertFalse(returning.stopGlide(at: 1.15), "端への戻り中は false")
    XCTAssertTrue(returning.isReturning, "端への戻りは続く")

    p.glide(to: SIMD2(0, 300), glide, at: 1.0)
    let mid = p.shown(at: 1.1).y
    XCTAssertTrue(p.stopGlide(at: 1.1))
    XCTAssertFalse(p.isAdvancing)
    XCTAssertEqual(p.shown(at: 1.5).y, mid, accuracy: 1e-9, "止めた時刻の位置に留まる")
  }

  /// `placeX(_:at:)` は送っている途中でも横の範囲に収め、端への戻り中は戻りを打ち切って端へ収めつつ横を範囲内に置く。
  func testPlaceXClampsDuringGlideAndCancelsReturning() {
    var p = resting(at: 100)
    p.glide(to: SIMD2(0, 300), glide, at: 1.0)
    p.placeX(99_999, at: 1.05)
    XCTAssertEqual(p.shown(at: 1.1).x, p.maximum.x, accuracy: 1e-9, "上限へ収める")
    p.placeX(-50, at: 1.05)
    XCTAssertEqual(p.shown(at: 1.1).x, 0, accuracy: 1e-9, "下限 0 へ収める")

    var returning = resting(at: 0)
    _ = returning.apply(
      ScrollInput(timestamp: 1.0, delta: SIMD2(0, 100), precise: true, phase: .began))
    _ = returning.apply(
      ScrollInput(timestamp: 1.1, delta: .zero, precise: true, phase: .ended))
    XCTAssertTrue(returning.isReturning)
    returning.placeX(40, at: 1.15)
    XCTAssertFalse(returning.isReturning, "端への戻りを打ち切る")
    XCTAssertEqual(returning.shown(at: 2.0), SIMD2(40, 0), "端へ収めつつ横を範囲内に置く")
  }

  /// `retargetGlide(toY:)` は送り中だけ true を返し、`ScrollState.commit` は着地済み（`.idle`）なら
  /// 縦位置を新目的地へ `place` で補完し、操作中（`.tracking`）は割り込まない。
  func testRetargetGlideReturnsBoolAndScrollStateFallsBackWhenSettled() {
    var p = resting(at: 100)
    XCTAssertFalse(p.retargetGlide(toY: 400), "待機中は false")
    p.glide(to: SIMD2(0, 300), glide, at: 1.0)
    XCTAssertTrue(p.retargetGlide(toY: 360), "送り中は true")
    p.settle(at: 1.3)
    XCTAssertEqual(p.shown(at: 1.3).y, 360, accuracy: 1e-9)
    XCTAssertFalse(p.retargetGlide(toY: 420), "着地後は false")

    // ScrollState: 着地直後の TOCTOU（.idle へ遷移済み）では retargetGlideY を place へフォールバックし横位置を保つ。
    var state = ScrollState()
    state.limits = p.limits
    state.syncLimits()
    state.physics.place(SIMD2(55, 300))
    state.commit(
      ScrollBox.Commit(material: nil, remeasure: nil, limits: nil, retargetGlideY: 332))
    XCTAssertEqual(state.physics.shown(at: 2.0), SIMD2(55, 332), "着地済みなら横位置を保って縦を補正")

    // ScrollState: 範囲超過の retargetGlideY も上限へクランプして補完する。
    state.commit(
      ScrollBox.Commit(material: nil, remeasure: nil, limits: nil, retargetGlideY: 99_999))
    XCTAssertEqual(state.physics.shown(at: 2.0).y, state.limits.maximum.y, accuracy: 1e-9)

    // ScrollState: 利用者のトラックパッド操作中（.tracking）は retargetGlideY で奪わない。
    _ = state.physics.apply(
      ScrollInput(timestamp: 3.0, delta: SIMD2(0, 20), precise: true, phase: .began))
    let tracked = state.physics.shown(at: 3.0)
    state.commit(
      ScrollBox.Commit(material: nil, remeasure: nil, limits: nil, retargetGlideY: 100))
    XCTAssertEqual(state.physics.shown(at: 3.0), tracked, "操作中の位置を奪わない")
  }
}
