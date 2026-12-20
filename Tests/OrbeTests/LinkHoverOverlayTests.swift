import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `LinkHoverOverlay` の非対話透過性（`hitTest == nil`・非フォーカス）、ポインタ移動・URL 切替・
/// リサイズ・クリアへの追従、およびホバー表示中の `UpdateState` トースト出現／消滅への動的追従を守る。
///
/// 壊れると何が起きるか。内部の `NSVisualEffectView` がポインタやクリックを奪って端末操作・選択を阻害し
/// ホバーが明滅する、URL 切替やウィンドウ縮小にチップが追従しない、ホバー中に更新トーストが現れても
/// チップが重なったままになる。
@MainActor
final class LinkHoverOverlayTests: OrbeTestCase {
  /// 実 `NSHostingView` と `GlassPanel` を内包して表示中でも、オーバーレイはヒットテストを透過し
  /// フォーカスを受け取らず、親ビューのポインタ所有を妨げない。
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

  /// ポインタの退避移動・別 URL への切替・ビューポート縮小・`clear()` で表示モデルが正しく更新される。
  func testOverlayUpdatesOnPointerMoveURLChangeResizeAndClear() {
    let overlay = LinkHoverOverlay(translucency: ChromeTranslucency(), updateState: nil)
    let viewport = CGSize(width: 800, height: 500)
    overlay.frame = NSRect(origin: .zero, size: viewport)
    let firstURL = "https://github.com/nakashima-takeo/orbe/pull/608"
    overlay.update(url: firstURL, windowPoint: NSPoint(x: 400, y: 250))
    XCTAssertEqual(overlay.model.corner, .bottomLeft)
    let initialDisplay = overlay.model.display

    // 同一配置内移動では表示と隅を維持する。
    overlay.updatePointer(windowPoint: NSPoint(x: 460, y: 310))
    XCTAssertEqual(overlay.model.corner, .bottomLeft)
    XCTAssertEqual(overlay.model.display, initialDisplay)

    // 左下帯へ入ると右下へ退避する。
    overlay.updatePointer(windowPoint: NSPoint(x: 100, y: 20))
    XCTAssertEqual(overlay.model.corner, .bottomRight)

    // 同じ配置・同じ推定幅帯のまま別 URL へ切り替えても表示内容が更新される。
    let secondURL = "https://evil.example/nakashima-takeo/orbe/pull/608"
    overlay.update(url: secondURL, windowPoint: NSPoint(x: 100, y: 20))
    XCTAssertEqual(
      overlay.model.display?.runs.map(\.text).joined(), secondURL,
      "配置が同じまま別 URL へ変わっても古いキャッシュで更新を飛ばさない")

    // ビューポートが狭くなると左上へ退避する。
    overlay.frame = NSRect(origin: .zero, size: CGSize(width: 240, height: 500))
    XCTAssertEqual(overlay.model.corner, .topLeft)

    overlay.clear()
    XCTAssertNil(overlay.model.display)
  }

  /// ホバー表示中に `UpdateState` のトースト可視が切り替わると、追加のポインタ移動なしで
  /// 即座に退避・復帰し、窓下端から十分上にあるオーバーレイ（コンポーザー直上など）はトーストと重複扱いしない。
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

    // コンポーザー領域分だけオーバーレイ下端が上にある場合（>= linkHoverClearanceHeight）はトーストと重ならない。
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

  /// 反転（flipped）親ビューに載った非 flipped オーバーレイでも、窓座標の単一契約で左下退避と
  /// オーバーレイ原点移動（サイドバー開閉など）へ自動追従する。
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
    // flipped 親の右下領域（x: 200..800, top: 40..500 → 窓座標 y: 0..460）。
    overlay.frame = NSRect(x: 200, y: 40, width: 600, height: 460)
    flipped.addSubview(overlay)

    // 窓座標 (280, 20) はオーバーレイ内の左下 (80, 20) → 右下へ退避。
    overlay.update(
      url: "https://github.com/nakashima-takeo/orbe/pull/608",
      windowPoint: NSPoint(x: 280, y: 20))
    flush(window)
    XCTAssertEqual(overlay.model.corner, .bottomRight)

    // サイドバーを閉じて原点が x=0 へ広がると、同じ窓座標 (280, 20) はローカル (280, 20) になり左下へ余裕が生まれる。
    overlay.frame = NSRect(x: 0, y: 40, width: 800, height: 460)
    flush(window)
    XCTAssertEqual(
      overlay.model.corner, .bottomRight,
      "幅が広がっても推定チップ幅が左余白を超える間は右下を維持する")

    // さらに短い URL で左余白に収まるケースでは、原点移動だけで左下へ戻る。
    overlay.frame = NSRect(x: 200, y: 40, width: 600, height: 460)
    overlay.update(url: "https://a.co", windowPoint: NSPoint(x: 240, y: 20))
    flush(window)
    XCTAssertEqual(overlay.model.corner, .bottomRight, "狭い左余白では右下退避")
    overlay.frame = NSRect(x: 0, y: 40, width: 800, height: 460)
    flush(window)
    XCTAssertEqual(overlay.model.corner, .bottomLeft, "原点移動で左余白が広がると自動で左下へ戻る")
  }
}
