import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class LinkHoverOverlayTests: OrbeTestCase {
  func testOverlayIsNonInteractiveAndDoesNotBlockParentHitTest() {
    let window = OrbeWindowFake()
    let size = NSSize(width: 800, height: 500)
    window.setContentSize(size)
    holdUntilTestEnds(window)

    let host = NSView(frame: NSRect(origin: .zero, size: size))
    window.contentView = host
    let overlay = LinkHoverOverlay(translucency: ChromeTranslucency(), updateState: nil)
    overlay.frame = host.bounds
    overlay.autoresizingMask = [.width, .height]
    host.addSubview(overlay)

    let veryLongURL =
      "https://github.com/nakashima-takeo/orbe/" + String(repeating: "segment/", count: 40)
      + "file.swift"
    overlay.update(url: veryLongURL, windowPoint: NSPoint(x: 400, y: 250))
    flush(window)

    XCTAssertNotNil(overlay.model.display, "前提: ホバーチップが表示状態である")
    XCTAssertFalse(overlay.acceptsFirstResponder, "ホバーオーバーレイはフォーカスを受け取らない")

    let chipPoint = NSPoint(x: 24, y: 20)
    XCTAssertNil(overlay.hitTest(chipPoint), "オーバーレイ自身の hitTest は常に透過する")
    XCTAssertTrue(
      host.hitTest(chipPoint) === host,
      "内部 NSVisualEffectView がチップ上の hitTest を奪わず親ビューがポインタを所有する")
    XCTAssertEqual(overlay.frame.size, size, "極長 URL でもオーバーレイ寸法が膨張しない")
  }

  func testOverlayUpdatesOnPointerMoveURLChangeResizeAndClear() {
    let overlay = LinkHoverOverlay(translucency: ChromeTranslucency(), updateState: nil)
    let viewport = CGSize(width: 800, height: 500)
    overlay.frame = NSRect(origin: .zero, size: viewport)
    let firstURL = "https://github.com/nakashima-takeo/orbe/pull/608"
    overlay.update(url: firstURL, windowPoint: NSPoint(x: 400, y: 250))
    XCTAssertEqual(overlay.model.corner, .bottomLeft)
    let initialDisplay = overlay.model.display

    overlay.updatePointer(windowPoint: NSPoint(x: 460, y: 310))
    XCTAssertEqual(overlay.model.corner, .bottomLeft)
    XCTAssertEqual(overlay.model.display, initialDisplay)

    overlay.updatePointer(windowPoint: NSPoint(x: 100, y: 20))
    XCTAssertEqual(overlay.model.corner, .bottomRight)

    let secondURL = "https://evil.example/nakashima-takeo/orbe/pull/608"
    overlay.update(url: secondURL, windowPoint: NSPoint(x: 100, y: 20))
    XCTAssertEqual(
      overlay.model.display?.runs.map(\.text).joined(), secondURL,
      "配置が同じまま別 URL へ変わっても古いキャッシュで更新を飛ばさない")

    overlay.frame = NSRect(origin: .zero, size: CGSize(width: 240, height: 500))
    XCTAssertEqual(overlay.model.corner, .topLeft)

    overlay.clear()
    XCTAssertNil(overlay.model.display)
  }

  func testOverlayRepositionsImmediatelyWhenUpdateToastVisibilityChanges() {
    let window = OrbeWindowFake()
    let size = NSSize(width: 800, height: 500)
    window.setContentSize(size)
    holdUntilTestEnds(window)

    let updateState = UpdateState(currentVersion: "0.1.0")
    let host = NSView(frame: NSRect(origin: .zero, size: size))
    window.contentView = host
    let overlay = LinkHoverOverlay(translucency: ChromeTranslucency(), updateState: updateState)
    overlay.frame = host.bounds
    overlay.autoresizingMask = [.width, .height]
    host.addSubview(overlay)

    overlay.update(
      url:
        "https://github.com/nakashima-takeo/orbe/blob/main/Sources/Orbe/Core/Terminal/Actions.swift",
      windowPoint: NSPoint(x: 100, y: 20))
    flush(window)
    XCTAssertEqual(overlay.model.corner, .bottomRight, "前提: トースト非表示時は右下へ退避している")

    updateState.markReady(
      UpdateState.ReadyInfo(version: "0.2.0", notes: "### 更新", date: Date(), size: 1024))
    flush(window)
    XCTAssertEqual(overlay.model.corner, .topLeft, "ホバー中のトースト出現で即座に左上へ退避する")

    overlay.frame = NSRect(
      x: 0, y: UpdateToastView.linkHoverClearanceHeight + 12,
      width: size.width, height: size.height - (UpdateToastView.linkHoverClearanceHeight + 12))
    overlay.updatePointer(
      windowPoint: NSPoint(x: 100, y: UpdateToastView.linkHoverClearanceHeight + 28))
    flush(window)
    XCTAssertEqual(
      overlay.model.corner, .bottomRight,
      "トースト占有高より上に配置されたオーバーレイでは右下退避を妨げない")

    overlay.frame = host.bounds
    overlay.updatePointer(windowPoint: NSPoint(x: 100, y: 20))
    flush(window)
    XCTAssertEqual(overlay.model.corner, .topLeft, "下端へ戻すと再びトースト重複判定が効く")

    updateState.dismissToast()
    flush(window)
    XCTAssertEqual(overlay.model.corner, .bottomRight, "トースト消滅で即座に右下へ戻る")
  }

  func testOverlayConvertsWindowPointInsideFlippedParentAndFollowsOriginShift() {
    final class FlippedHost: NSView {
      override var isFlipped: Bool { true }
    }

    let window = OrbeWindowFake()
    let size = NSSize(width: 800, height: 500)
    window.setContentSize(size)
    holdUntilTestEnds(window)

    let flipped = FlippedHost(frame: NSRect(origin: .zero, size: size))
    window.contentView = flipped
    let overlay = LinkHoverOverlay(translucency: ChromeTranslucency(), updateState: nil)
    overlay.frame = NSRect(x: 200, y: 40, width: 600, height: 460)
    flipped.addSubview(overlay)

    overlay.update(
      url: "https://github.com/nakashima-takeo/orbe/pull/608",
      windowPoint: NSPoint(x: 280, y: 20))
    flush(window)
    XCTAssertEqual(overlay.model.corner, .bottomRight)

    overlay.frame = NSRect(x: 0, y: 40, width: 800, height: 460)
    flush(window)
    XCTAssertEqual(
      overlay.model.corner, .bottomRight,
      "幅が広がっても推定チップ幅が左余白を超える間は右下を維持する")

    overlay.frame = NSRect(x: 200, y: 40, width: 600, height: 460)
    overlay.update(url: "https://a.co", windowPoint: NSPoint(x: 240, y: 20))
    flush(window)
    XCTAssertEqual(overlay.model.corner, .bottomRight, "狭い左余白では右下退避")
    overlay.frame = NSRect(x: 0, y: 40, width: 800, height: 460)
    flush(window)
    XCTAssertEqual(overlay.model.corner, .bottomLeft, "原点移動で左余白が広がると自動で左下へ戻る")
  }
}
