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

  /// 送っている途中に目的地が替わっても、始まりの時刻と始まりの位置を保って続き、寄せ直さない。
  func testRetargetingKeepsTheRunningGlide() {
    var p = resting(at: 0)
    p.glide(to: SIMD2(0, 1500), glide, at: 1.0)
    p.glide(to: SIMD2(0, 1600), glide, at: 1.1)
    XCTAssertEqual(
      p.shown(at: 1.12).y, 1200 + 400 * glide.progress(at: 0.5), accuracy: 1e-9,
      "始まりの位置 1200 と時刻 1.0 のまま、目的地だけ替わる")
    p.settle(at: 1.3)
    XCTAssertEqual(p.shown(at: 1.3).y, 1600)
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
    touched.apply(ScrollInput(timestamp: 1.1, delta: .zero, precise: true, phase: .mayBegin))
    XCTAssertFalse(touched.isGliding(at: 1.15))
    XCTAssertEqual(touched.shown(at: 1.5).y, mid, accuracy: 1e-9, "触れた位置で止まる")

    var wheeled = resting(at: 100)
    wheeled.glide(to: SIMD2(0, 300), glide, at: 1.0)
    wheeled.apply(ScrollInput(timestamp: 1.1, delta: SIMD2(0, -1), precise: false))
    XCTAssertFalse(wheeled.isGliding(at: 1.15))

    var sideways = resting(at: 100)
    sideways.glide(to: SIMD2(0, 300), glide, at: 1.0)
    sideways.placeX(50)
    XCTAssertTrue(sideways.isGliding(at: 1.1))
    sideways.settle(at: 1.3)
    XCTAssertEqual(sideways.shown(at: 1.3), SIMD2(50, 300))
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
}
