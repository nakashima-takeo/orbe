import Metal
import XCTest

@testable import OrbeEditorEngine

final class ImageAtlasTests: XCTestCase {
  private var nextKey = 0

  private func pixels(_ side: Int) -> ZonePixels {
    nextKey += 1
    return ZonePixels(
      key: nextKey, width: side, height: side,
      bytes: [UInt8](repeating: 0xFF, count: side * side * 4))
  }

  private func atlas() throws -> ImageAtlas {
    ImageAtlas(device: try XCTUnwrap(MTLCreateSystemDefaultDevice()))
  }

  func testImagesAtTheLimitFillEveryPageAndAFullAtlasKeepsItsPlacesUntilReset() throws {
    let atlas = try atlas()
    let side = ImageAtlas.maximumSide
    atlas.beginFrame()
    let placed = (0..<(4 * ImageAtlas.maximumPages)).map { _ in pixels(side) }
    for image in placed { XCTAssertNotNil(atlas.entry(image), "1 頁に 4 枚ずつ入る") }
    XCTAssertFalse(atlas.isFull)
    atlas.beginFrame()
    XCTAssertNil(atlas.entry(pixels(side)))
    XCTAssertTrue(atlas.isFull, "前のコマの画像が場所を取っていれば、埋まったことを示す")
    XCTAssertNil(atlas.entry(pixels(1)), "作り直すまで新しい画像は置かない")
    XCTAssertNotNil(atlas.entry(placed[0]), "置いた場所は空けない")
    atlas.reset()
    XCTAssertFalse(atlas.isFull)
    atlas.beginFrame()
    XCTAssertNotNil(atlas.entry(pixels(side)))
  }

  func testAFrameThatAloneOverflowsDropsTheRestWithoutAskingForAReset() throws {
    let atlas = try atlas()
    let side = ImageAtlas.maximumSide
    atlas.beginFrame()
    let placed = (0..<(4 * ImageAtlas.maximumPages)).map { _ in pixels(side) }
    for image in placed { XCTAssertNotNil(atlas.entry(image)) }
    XCTAssertNil(atlas.entry(pixels(side)), "収まらない画像は描かない")
    XCTAssertFalse(atlas.isFull, "作り直しを求めない")
    atlas.beginFrame()
    XCTAssertNotNil(atlas.entry(placed[0]), "置いた画像は次のコマでも使える")
  }
}
