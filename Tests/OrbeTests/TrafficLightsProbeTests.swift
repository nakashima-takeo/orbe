import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

final class TrafficLightsProbeTests: OrbeTestCase {
  override func setUp() {
    super.setUp()
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
  }

  private func settle() {
    nextTurn()
  }

  private func band() -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: -20000, y: -20000, width: 400, height: 32),
      styleMask: [.borderless], backing: .buffered, defer: false)
    holdUntilTestEnds(window)
    return window
  }

  private func launched() -> WindowController {
    let wc = WindowController()
    wc.window.contentView?.layoutSubtreeIfNeeded()
    settle()
    return wc
  }

  func testProbeReadsTrafficLightsAgainWhenTheyReturnOnExitFullScreen() throws {
    let wc = launched()
    let windowed = wc.statusModel.trafficLights
    guard case .over(let centerY) = windowed else {
      return XCTFail("窓状態の製品窓では信号機は chrome の上にある: \(windowed)")
    }
    XCTAssertGreaterThan(centerY, 0, "信号機の中央は chrome 上端より下")
    XCTAssertLessThan(centerY, Chrome.headerHeight, "信号機の中央は上段の帯に収まる")

    let close = try XCTUnwrap(wc.window.standardWindowButton(.closeButton))
    band().contentView?.addSubview(close)
    XCTAssertNotNil(close.superview, "帯へ移っても superview は残る（在否を superview では測れない）")
    NotificationCenter.default.post(
      name: NSWindow.didEnterFullScreenNotification, object: wc.window)
    settle()
    XCTAssertEqual(wc.statusModel.trafficLights, .absent, "別窓の帯へ移った信号機は chrome の上に無い")

    wc.window.contentView?.addSubview(close)
    NotificationCenter.default.post(
      name: NSWindow.didExitFullScreenNotification, object: wc.window)
    settle()

    XCTAssertEqual(wc.statusModel.trafficLights, windowed)
  }
}
