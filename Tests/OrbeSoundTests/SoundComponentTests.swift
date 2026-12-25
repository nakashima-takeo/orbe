import XCTest

@testable import OrbeSound

final class SoundComponentTests: XCTestCase {

  func testGainMultiplierStaysBetweenOneMinusDepthAndOne() {
    let lfo = LFO(rate: 1, depth: 0.4)
    XCTAssertEqual(lfo.gainMultiplier(at: 0.25), 1.0, accuracy: 1e-9, "山で公称のまま")
    XCTAssertEqual(lfo.gainMultiplier(at: 0.75), 0.6, accuracy: 1e-9, "谷で 1−depth")
  }
}
