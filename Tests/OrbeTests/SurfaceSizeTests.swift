import CoreGraphics
import XCTest

@testable import Orbe

final class SurfaceSizeTests: OrbeTestCase {
  func testValidBoundsReturnFlooredPixels() {
    let retina = SurfaceView.surfacePixels(bounds: CGSize(width: 800, height: 500), scale: 2)
    XCTAssertEqual(retina?.width, 1600)
    XCTAssertEqual(retina?.height, 1000)
    let fractional = SurfaceView.surfacePixels(
      bounds: CGSize(width: 100.4, height: 50.9), scale: 1.5)
    XCTAssertEqual(fractional?.width, 150)
    XCTAssertEqual(fractional?.height, 76)
  }

  func testInvalidOrZeroAreaFramesReturnNil() {
    let frames: [(CGSize, CGFloat)] = [
      (CGSize(width: -10, height: 500), 2),
      (CGSize(width: 800, height: 0), 2),
      (CGSize(width: 800, height: 500), 0),
      (CGSize(width: 800, height: 500), -2),
      (CGSize(width: CGFloat.nan, height: 500), 2),
      (CGSize(width: 800, height: 500), .nan),
      (CGSize(width: 800, height: CGFloat.infinity), 2),
      (CGSize(width: 0.4, height: 0.4), 1),
    ]
    for (bounds, scale) in frames {
      XCTAssertNil(SurfaceView.surfacePixels(bounds: bounds, scale: scale), "\(bounds) × \(scale)")
    }
  }
}
