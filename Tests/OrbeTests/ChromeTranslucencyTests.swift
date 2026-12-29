import AppKit
import SwiftUI
import XCTest

@testable import Orbe

final class ChromeTranslucencyTests: OrbeTestCase {

  func testTranslucentScalesOpacityByPercent() {
    let r = ChromeTranslucency.resolve(percent: 60, isFullScreen: false, blur: false)
    XCTAssertEqual(r.effectiveOpacity, 0.6, accuracy: 0.0001, "60% → 0.6 へスケール")
    XCTAssertTrue(r.translucent, "60%・非フルスクリーン → 透過")
    XCTAssertFalse(r.blur, "blur=false はそのまま false")
    XCTAssertTrue(
      ChromeTranslucency.resolve(percent: 60, isFullScreen: false, blur: true).blur,
      "透過中の blur=true はすりガラスとして通る")
  }

  func testOpaqueCollapsesToOneAndDisablesBlur() {
    let r = ChromeTranslucency.resolve(percent: 100, isFullScreen: false, blur: true)
    XCTAssertEqual(r.effectiveOpacity, 1, "100% → 不透明（1.0）")
    XCTAssertFalse(r.translucent, "100% → 非透過")
    XCTAssertFalse(r.blur, "不透明時は blur 希望でも false へ畳む")
  }

  func testFullScreenIsAlwaysOpaque() {
    let r = ChromeTranslucency.resolve(percent: 60, isFullScreen: true, blur: true)
    XCTAssertEqual(r.effectiveOpacity, 1, "フルスクリーン → 不透明")
    XCTAssertFalse(r.translucent)
    XCTAssertFalse(r.blur, "フルスクリーンは blur も無効")
  }

  func testOpaqueKeepsBaseFillOpaqueButAdditiveBaseClear() {
    let t = ChromeTranslucency()
    XCTAssertEqual(alpha(t.baseFill), 1, accuracy: 0.0001, "不透明時 baseFill は不透明 bgBase")
    XCTAssertEqual(alpha(t.additiveBase), 0, accuracy: 0.0001, "不透明時 additiveBase は clear")
  }

  func testTranslucentScalesBothFillsEqually() {
    let t = ChromeTranslucency()
    t.update(percent: 60, isFullScreen: false, blur: false)
    XCTAssertEqual(alpha(t.baseFill), 0.6, accuracy: 0.0001, "透過 60% → baseFill は 0.6 へ")
    XCTAssertEqual(alpha(t.additiveBase), 0.6, accuracy: 0.0001, "透過時 additiveBase も同濃度 0.6")
  }

  private func alpha(_ color: Color) -> CGFloat { NSColor(color).alphaComponent }
}
