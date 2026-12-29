import AppKit
import CoreText
import XCTest

@testable import Orbe

extension LinkHoverFormatterTests {
  func testFittedProtectsRealHostForLongSubdomainAndEmptyUserinfo() {
    let subdomain = LinkHoverFormatter.parse(
      "https://github.com-account-security-check-v2.evil.example/a/b/c/d/e/f/login.html")
    let fitWide = LinkHoverFormatter.fitted(subdomain, maxTextWidth: 406)
    XCTAssertEqual(
      primaryText(fitWide), "github.com-account-security-check-v2.evil.example",
      "実ホスト全体が収まる幅でパス末尾予約により登録ドメインが落ちない")
    assertFitsWidth(fitWide, maxTextWidth: 406)

    let fitNarrow = LinkHoverFormatter.fitted(subdomain, maxTextWidth: 240)
    XCTAssertTrue(primaryText(fitNarrow).hasSuffix("evil.example"), "狭幅でも登録ドメイン末尾を保護する")
    XCTAssertTrue(joinedText(fitNarrow).hasSuffix("…"), "非空パスが省略された末尾記号を落とさない")
    assertFitsWidth(fitNarrow, maxTextWidth: 240)

    let emptyUser = LinkHoverFormatter.parse(
      "https://@github.com-account-security-check-v2.evil.example/a/b/c/login.html")
    let fitEmptyUser = LinkHoverFormatter.fitted(emptyUser, maxTextWidth: 240)
    XCTAssertTrue(primaryText(fitEmptyUser).hasSuffix("evil.example"), "空 userinfo@ でも登録ドメインを保護する")
    XCTAssertTrue(joinedText(fitEmptyUser).contains("@"))
    assertFitsWidth(fitEmptyUser, maxTextWidth: 240)

    for raw in [
      "https://github.com-account-security-check-v2.evil.example/a/b/\u{202E}c/d/login.html",
      "https://@github.com-account-security-check-v2.evil.example/a/b/\u{202E}c/d/login.html",
    ] {
      let fitted = LinkHoverFormatter.fitted(LinkHoverFormatter.parse(raw), maxTextWidth: 240)
      XCTAssertTrue(primaryText(fitted).hasSuffix("evil.example"), raw)
      XCTAssertEqual(fitted.runs.filter { $0.tone == .unsafe }.map(\.text), ["\\u{202E}"], raw)
      assertFitsWidth(fitted, maxTextWidth: 240)
    }
  }

  func testFittedFitsWithinActualCTLineWidthWhenLineExceedsUnitSum() {
    let expandingRaw =
      "https://example.com/" + String(repeating: "ஆத", count: 16) + "/\u{202E}/"
      + String(repeating: "ஆத", count: 16) + "/end"
    let expanding = LinkHoverFormatter.parse(expandingRaw)
    let sumOfUnits = LinkHoverFormatter.totalWidth(expanding.units)
    XCTAssertGreaterThan(
      expanding.fullTextWidth, sumOfUnits,
      "前提: 実描画 CTLine 幅が 1 文字合算幅を上回る")

    let betweenWidth = (sumOfUnits + expanding.fullTextWidth) / 2
    let fitBetween = LinkHoverFormatter.fitted(expanding, maxTextWidth: betweenWidth)
    XCTAssertTrue(joinedText(fitBetween).contains("…"), "実描画幅超過時は省略を発動する")
    XCTAssertEqual(fitBetween.runs.filter { $0.tone == .unsafe }.map(\.text), ["\\u{202E}"])
    assertFitsWidth(fitBetween, maxTextWidth: betweenWidth)

    let narrowWidth: CGFloat = 300
    let fitExpandingNarrow = LinkHoverFormatter.fitted(expanding, maxTextWidth: narrowWidth)
    XCTAssertEqual(fitExpandingNarrow.runs.filter { $0.tone == .unsafe }.map(\.text), ["\\u{202E}"])
    assertFitsWidth(fitExpandingNarrow, maxTextWidth: narrowWidth)

    let mixedCJKRaw =
      "https://example.com/" + String(repeating: "日本語/", count: 6) + "\u{202E}"
      + String(repeating: "/日本語", count: 6) + "/end"
    let mixedCJK = LinkHoverFormatter.parse(mixedCJKRaw)
    for width in [mixedCJK.fullTextWidth - 1, narrowWidth] {
      let fitted = LinkHoverFormatter.fitted(mixedCJK, maxTextWidth: width)
      XCTAssertTrue(joinedText(fitted).contains("…"), "width=\(width) で実描画幅超過時は省略する")
      XCTAssertEqual(fitted.runs.filter { $0.tone == .unsafe }.map(\.text), ["\\u{202E}"])
      assertFitsWidth(fitted, maxTextWidth: width)
    }
  }

  func testFittedPreservesTrailingEllipsisForNonEmptyRestAndAvoidsDoubleEllipsis() {
    let withRest = LinkHoverFormatter.parse(
      "https://user@very-long-service-hostname.evil.example/admin/delete?confirm=1")
    for width in stride(from: CGFloat(120), through: CGFloat(360), by: 20) {
      let fitted = LinkHoverFormatter.fitted(withRest, maxTextWidth: width)
      let text = joinedText(fitted)
      XCTAssertTrue(
        text.hasSuffix("…") || text.hasSuffix("1"),
        "width=\(width) で非空 rest が末尾 … 無しに消失しない（実際: \(text)）")
      XCTAssertFalse(text.contains("……"), "width=\(width) で二重省略記号を出さない")
      assertFitsWidth(fitted, maxTextWidth: width)
    }

    let unsafeCases = [
      "https://user@long-host-\u{202E}-name.evil.example/path/end",
      "https://user@long-host-name.evil.example/a/b/\u{202E}c/d",
      "https://long-\u{202E}-userinfo@evil.example/path/end",
      "file:///Users/a/b/\u{202E}c/very-long-filename-document.txt",
    ]
    for raw in unsafeCases {
      let parsed = LinkHoverFormatter.parse(raw)
      for width in stride(from: CGFloat(65), through: CGFloat(140), by: 5) {
        let fitted = LinkHoverFormatter.fitted(parsed, maxTextWidth: width)
        let text = joinedText(fitted)
        XCTAssertFalse(text.contains("……"), "width=\(width) で二重省略記号を出さない: \(text)")
        XCTAssertEqual(
          fitted.runs.filter { $0.tone == .unsafe }.map(\.text), ["\\u{202E}"],
          "width=\(width) で危険トークンを失わない: \(raw)")
      }
    }
  }

  func testFittedFileURLProtectsFilenameOverLongSuffixAndPreservesRemoteHost() {
    let longQuery =
      "file:///Users/nakashimatakeo/github/orbe/Sources/Orbe/App.swift?"
      + String(repeating: "token=1234567890&", count: 5) + "#very-long-anchor-name"
    let fitQuery = LinkHoverFormatter.fitted(LinkHoverFormatter.parse(longQuery), maxTextWidth: 280)
    XCTAssertEqual(primaryText(fitQuery), "App.swift", "長いクエリ／フラグメントに押されてファイル名が消えない")
    XCTAssertFalse(joinedText(fitQuery).hasSuffix("App.swift"), "非空 suffix の省略記号または末尾を落とさない")
    assertFitsWidth(fitQuery, maxTextWidth: 280)

    let suffixUnsafe =
      "file:///Users/a/deep/nested/path/report.md?long_param=1234567890&hidden=\u{202E}tail_end"
    let fitSuffixUnsafe = LinkHoverFormatter.fitted(
      LinkHoverFormatter.parse(suffixUnsafe), maxTextWidth: 260)
    XCTAssertEqual(primaryText(fitSuffixUnsafe), "report.md")
    XCTAssertEqual(
      fitSuffixUnsafe.runs.filter { $0.tone == .unsafe }.map(\.text), ["\\u{202E}"])
    assertFitsWidth(fitSuffixUnsafe, maxTextWidth: 260)

    let remote = LinkHoverFormatter.parse(
      "file://evil-remote-server.example/Users/nakashimatakeo/very/deep/nested/important-doc.md")
    let fitRemoteWide = LinkHoverFormatter.fitted(remote, maxTextWidth: 380)
    XCTAssertTrue(joinedText(fitRemoteWide).contains("evil-remote-server.example"))
    XCTAssertEqual(primaryText(fitRemoteWide), "important-doc.md")
    assertFitsWidth(fitRemoteWide, maxTextWidth: 380)

    let fitRemoteTight = LinkHoverFormatter.fitted(remote, maxTextWidth: 240)
    XCTAssertTrue(joinedText(fitRemoteTight).contains(".example"), "狭幅でも別ホスト末尾を保護する")
    XCTAssertTrue(primaryText(fitRemoteTight).hasSuffix(".md"), "狭幅でもファイル名末尾を保護する")
    assertFitsWidth(fitRemoteTight, maxTextWidth: 240)
  }

  func testAttributedTextPreventsVisualReorderingForRTLURLsInCoreText() {
    let urls = [
      "https://א@ב/path",
      "https://א:8080/ב",
      "https://א/ב/127.0.0.1",
      "file:///tmp/א/ב.sh",
    ]
    for url in urls {
      let display = LinkHoverFormatter.parse(url).display
      XCTAssertEqual(
        visualOrderText(for: display), url,
        "CoreText の視覚順が論理順と一致する（コンポーネント逆転しない）: \(url)")
    }

    let longRTL = LinkHoverFormatter.parse(
      "https://א/very/long/middle/directory/segment/ב/127.0.0.1")
    let fittedRTL = LinkHoverFormatter.fitted(longRTL, maxTextWidth: 200)
    XCTAssertTrue(joinedText(fittedRTL).contains("…"))
    XCTAssertEqual(
      visualOrderText(for: fittedRTL), joinedText(fittedRTL),
      "省略記号 … を挟む強 RTL URL でも視覚順が逆転しない")
    assertFitsWidth(fittedRTL, maxTextWidth: 200)
  }

  func testPlacementStabilizesBottomRightWidthAndReservesTopTrailing() {
    let viewport = CGSize(width: 800, height: 500)
    let rightA = LinkHoverPlacement.resolve(
      pointer: NSPoint(x: 80, y: 20), viewportSize: viewport,
      estimatedChipWidth: 300)
    let rightB = LinkHoverPlacement.resolve(
      pointer: NSPoint(x: 160, y: 20), viewportSize: viewport,
      estimatedChipWidth: 300)
    XCTAssertEqual(rightA, .init(corner: .bottomRight, maxWidth: 300))
    XCTAssertEqual(rightB, rightA, "右下退避で自然幅が収まる間はポインタ X 移動で maxWidth が変わらない")

    let rightTight = LinkHoverPlacement.resolve(
      pointer: NSPoint(x: 160, y: 20), viewportSize: viewport,
      estimatedChipWidth: 700)
    XCTAssertEqual(
      rightTight,
      .init(
        corner: .bottomRight,
        maxWidth: viewport.width - LinkHoverPlacement.inset - 160
          - LinkHoverPlacement.avoidanceMarginX))

    let searchReserved = SurfaceView.linkHoverSearchBarReservedTrailing
    let toastReserved = UpdateToastView.linkHoverReservedTrailing
    let expectedTopLeft = viewport.width - LinkHoverPlacement.inset - searchReserved
    let topLeftByToast = LinkHoverPlacement.resolve(
      pointer: NSPoint(x: 100, y: 20), viewportSize: viewport,
      estimatedChipWidth: 500, bottomTrailingReserved: toastReserved,
      topTrailingReserved: searchReserved)
    XCTAssertEqual(topLeftByToast, .init(corner: .topLeft, maxWidth: expectedTopLeft))

    let topLeftByNarrowToast = LinkHoverPlacement.resolve(
      pointer: NSPoint(x: 300, y: 200), viewportSize: CGSize(width: 600, height: 500),
      estimatedChipWidth: 500, bottomTrailingReserved: toastReserved,
      topTrailingReserved: searchReserved)
    XCTAssertEqual(
      topLeftByNarrowToast,
      .init(corner: .topLeft, maxWidth: 600 - LinkHoverPlacement.inset - searchReserved))

    let bottomUnaffected = LinkHoverPlacement.resolve(
      pointer: NSPoint(x: 400, y: 200), viewportSize: viewport,
      estimatedChipWidth: 500, topTrailingReserved: searchReserved)
    XCTAssertEqual(
      bottomUnaffected,
      .init(corner: .bottomLeft, maxWidth: viewport.width - LinkHoverPlacement.inset * 2))
  }

  private func visualOrderText(for display: LinkHoverDisplay) -> String {
    let raw = String(LinkHoverChip.attributedText(for: display).characters)
    let nsString = raw as NSString
    let ctLine = CTLineCreateWithAttributedString(
      NSAttributedString(string: raw, attributes: [.font: Theme.Typography.codeSmall]))
    let runs = CTLineGetGlyphRuns(ctLine) as! [CTRun]
    let bidiControls: Set<UInt16> = [0x200E, 0x2066, 0x2069]

    var units: [UInt16] = []
    for run in runs {
      let count = CTRunGetGlyphCount(run)
      guard count > 0 else { continue }
      var indices = [CFIndex](repeating: 0, count: count)
      CTRunGetStringIndices(run, CFRange(location: 0, length: count), &indices)
      for idx in indices where idx >= 0 && idx < nsString.length {
        let codeUnit = nsString.character(at: idx)
        if !bidiControls.contains(codeUnit) {
          units.append(codeUnit)
        }
      }
    }
    return String(utf16CodeUnits: units, count: units.count)
  }
}
