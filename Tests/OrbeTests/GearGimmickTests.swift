import CoreGraphics
import SwiftUI
import XCTest

@testable import Orbe

final class GearGimmickTests: OrbeTestCase {
  private let sampleGeometry = GearGimmickGeometry(
    windowSize: CGSize(width: 960, height: 640),
    originRect: CGRect(x: 932, y: 4, width: 22, height: 20))

  func testKindPickUsesOnePercentPerimeterThreshold() {
    XCTAssertEqual(GearGimmickKind.pick(roll: 0.0), .windowPerimeter)
    XCTAssertEqual(GearGimmickKind.pick(roll: 0.0099), .windowPerimeter)
    XCTAssertEqual(GearGimmickKind.pick(roll: 0.01), .topBarRoll)
    XCTAssertEqual(GearGimmickKind.pick(roll: 0.5), .topBarRoll)
    XCTAssertEqual(GearGimmickKind.pick(roll: 0.9999), .topBarRoll)
  }

  func testPolicyIgnoresEnvironmentWhenNotIsolated() {
    let env = ["ORBE_GEAR_DWELL_SECONDS": "1.5", "ORBE_GEAR_GIMMICK": "c"]
    let policy = GearGimmickPolicy.resolve(isIsolated: false, env: env)
    XCTAssertEqual(policy.dwellSeconds, GearGimmickPolicy.defaultDwellSeconds)
    XCTAssertNil(policy.forcedKind)
  }

  func testPolicyAppliesOverridesOnlyWhenIsolated() {
    let cPolicy = GearGimmickPolicy.resolve(
      isIsolated: true, env: ["ORBE_GEAR_DWELL_SECONDS": "1.5", "ORBE_GEAR_GIMMICK": " C "])
    XCTAssertEqual(cPolicy.dwellSeconds, 1.5, accuracy: 1e-9)
    XCTAssertEqual(cPolicy.forcedKind, .windowPerimeter)

    let aPolicy = GearGimmickPolicy.resolve(
      isIsolated: true, env: ["ORBE_GEAR_DWELL_SECONDS": "0", "ORBE_GEAR_GIMMICK": "A"])
    XCTAssertEqual(aPolicy.dwellSeconds, GearGimmickPolicy.defaultDwellSeconds)
    XCTAssertEqual(aPolicy.forcedKind, .topBarRoll)

    let invalid = GearGimmickPolicy.resolve(
      isIsolated: true,
      env: ["ORBE_GEAR_DWELL_SECONDS": "nan", "ORBE_GEAR_GIMMICK": "unknown"])
    XCTAssertEqual(invalid.dwellSeconds, GearGimmickPolicy.defaultDwellSeconds)
    XCTAssertNil(invalid.forcedKind)
  }

  func testControllerLifecycleEnforcesSingleRunAndIdMatching() {
    let controller = GearGimmickController()
    let policyA = GearGimmickPolicy(dwellSeconds: 10, forcedKind: .topBarRoll)
    let policyC = GearGimmickPolicy(dwellSeconds: 10, forcedKind: .windowPerimeter)
    let start = Date(timeIntervalSinceReferenceDate: 1000)

    XCTAssertFalse(controller.isActive)
    controller.trigger(policy: policyA, now: start)
    let first = controller.activeRun
    XCTAssertNotNil(first)
    XCTAssertEqual(first?.kind, .topBarRoll)

    controller.trigger(policy: policyC, now: start.addingTimeInterval(1))
    XCTAssertEqual(controller.activeRun, first, "走行中の二重発火は無視する")

    controller.finish(id: UUID())
    XCTAssertEqual(controller.activeRun, first, "別 ID の終了通知は無視する")

    controller.finish(id: first!.id)
    XCTAssertNil(controller.activeRun)

    controller.trigger(policy: policyC, now: start.addingTimeInterval(5))
    XCTAssertEqual(controller.activeRun?.kind, .windowPerimeter)
    controller.cancel()
    XCTAssertNil(controller.activeRun)
  }

  func testTopBarRollTrackBoundariesPhysicsAndInvisibleWarp() {
    let geo = sampleGeometry
    let duration = GearGimmickKind.topBarRoll.duration

    for t in [-1.0, 0.0, duration, duration + 2.0] {
      let pose = GearGimmickTrack.pose(kind: .topBarRoll, elapsed: t, geometry: geo)
      XCTAssertEqual(pose.center.x, geo.home.x, accuracy: 0.01)
      XCTAssertEqual(pose.center.y, geo.home.y, accuracy: 0.01)
      XCTAssertEqual(pose.angle, 90, accuracy: 0.01)
      XCTAssertEqual(pose.opacity, 1, accuracy: 0.01)
    }

    let rollStart = GearGimmickTrack.pose(
      kind: .topBarRoll, elapsed: duration * 0.24, geometry: geo)
    let rollMid = GearGimmickTrack.pose(kind: .topBarRoll, elapsed: duration * 0.50, geometry: geo)
    let rollEnd = GearGimmickTrack.pose(kind: .topBarRoll, elapsed: duration * 0.70, geometry: geo)
    XCTAssertEqual(rollStart.center.y, rollEnd.center.y, accuracy: 0.01)
    XCTAssertGreaterThan(rollStart.center.x, rollMid.center.x)
    XCTAssertGreaterThan(rollMid.center.x, rollEnd.center.x)
    XCTAssertLessThanOrEqual(rollEnd.center.x, GearGimmickTrack.offscreenLeftX)
    let expectedDelta = Double(rollStart.center.x - rollEnd.center.x) * GearGimmickTrack.degPerPt
    XCTAssertEqual(rollStart.angle - rollEnd.angle, expectedDelta, accuracy: 0.05)

    for step in 0...20 {
      let p = 0.705 + (0.815 - 0.705) * Double(step) / 20.0
      let pose = GearGimmickTrack.pose(kind: .topBarRoll, elapsed: duration * p, geometry: geo)
      XCTAssertEqual(pose.opacity, 0, accuracy: 1e-6, "不可視区間は常に透過 0")
      XCTAssertTrue(
        pose.center.x <= GearGimmickTrack.offscreenLeftX
          || pose.center.x >= geo.windowSize.width + GearGimmickTrack.offscreenRightMargin,
        "不可視区間で画面内を横断しない")
    }
  }

  func testWindowPerimeterTrackPhysicsAndInvisibleWarp() {
    let geo = sampleGeometry
    let duration = GearGimmickKind.windowPerimeter.duration

    for t in [-0.5, 0.0, duration, duration + 1.0] {
      let pose = GearGimmickTrack.pose(kind: .windowPerimeter, elapsed: t, geometry: geo)
      XCTAssertEqual(pose.center.x, geo.home.x, accuracy: 0.01)
      XCTAssertEqual(pose.center.y, geo.home.y, accuracy: 0.01)
      XCTAssertEqual(pose.angle, 90, accuracy: 0.01)
      XCTAssertEqual(pose.opacity, 1, accuracy: 0.01)
    }

    let dropStart = GearGimmickTrack.pose(
      kind: .windowPerimeter, elapsed: duration * 0.11, geometry: geo)
    let dropEnd = GearGimmickTrack.pose(
      kind: .windowPerimeter, elapsed: duration * 0.34, geometry: geo)
    XCTAssertEqual(dropStart.center.x, dropEnd.center.x, accuracy: 0.01)
    XCTAssertLessThan(dropStart.center.y, dropEnd.center.y)
    let dropAngleDelta = Double(dropEnd.center.y - dropStart.center.y) * GearGimmickTrack.degPerPt
    XCTAssertEqual(dropStart.angle - dropEnd.angle, dropAngleDelta, accuracy: 0.05)

    let floorStart = GearGimmickTrack.pose(
      kind: .windowPerimeter, elapsed: duration * 0.44, geometry: geo)
    let floorEnd = GearGimmickTrack.pose(
      kind: .windowPerimeter, elapsed: duration * 0.78, geometry: geo)
    XCTAssertEqual(floorStart.center.y, floorEnd.center.y, accuracy: 0.01)
    XCTAssertLessThanOrEqual(floorEnd.center.x, GearGimmickTrack.offscreenLeftX)
    let floorAngleDelta =
      Double(floorStart.center.x - floorEnd.center.x) * GearGimmickTrack.degPerPt
    XCTAssertEqual(floorStart.angle - floorEnd.angle, floorAngleDelta, accuracy: 0.05)

    for step in 0...20 {
      let p = 0.785 + (0.855 - 0.785) * Double(step) / 20.0
      let pose = GearGimmickTrack.pose(kind: .windowPerimeter, elapsed: duration * p, geometry: geo)
      XCTAssertEqual(pose.opacity, 0, accuracy: 1e-6)
      XCTAssertTrue(
        pose.center.x <= GearGimmickTrack.offscreenLeftX
          || pose.center.x >= geo.windowSize.width + GearGimmickTrack.offscreenRightMargin)
    }
  }

  func testGearShapeBoundingBoxMatchesSixToothGeometry() {
    let bounds = GearShape().path(in: CGRect(x: 0, y: 0, width: 16, height: 16)).boundingRect
    // 12 時・6 時の歯先は r_out = 6.68（8 ± 6.68 = 1.32...14.68）、左右は 2/4/8/10 時歯の張り出し（約 1.90...14.10）。
    // addArc の向きが逆転すると外周へ大きくはみ出すため、ここで幾何破綻を検知する。
    XCTAssertEqual(bounds.minX, 1.90, accuracy: 0.2)
    XCTAssertEqual(bounds.maxX, 14.10, accuracy: 0.2)
    XCTAssertEqual(bounds.minY, 1.32, accuracy: 0.2)
    XCTAssertEqual(bounds.maxY, 14.68, accuracy: 0.2)
    XCTAssertEqual(bounds.midX, 8.0, accuracy: 0.01)
    XCTAssertEqual(bounds.midY, 8.0, accuracy: 0.01)
  }

  func testTopBarRollDropsBelowHomeEvenWithDownwardYShift() {
    let shifted = GearGimmickGeometry(
      windowSize: CGSize(width: 960, height: 640),
      originRect: CGRect(x: 932, y: 8, width: 22, height: 20))
    let duration = GearGimmickKind.topBarRoll.duration
    let landed = GearGimmickTrack.pose(
      kind: .topBarRoll, elapsed: duration * 0.16, geometry: shifted)
    XCTAssertGreaterThanOrEqual(landed.center.y, shifted.home.y + 2.0)
  }
}
