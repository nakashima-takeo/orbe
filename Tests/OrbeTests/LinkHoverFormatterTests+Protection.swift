import AppKit
import CoreText
import XCTest

@testable import Orbe

/// `LinkHoverFormatter` の構造保護境界（長サブドメイン・空 `userinfo@` 保護、正カーニング・和欧混在時の `CTLine` 実幅収束、
/// 非空 `rest` の末尾 `…` と二重省略記号抑止、`file://` の長クエリ／別ホスト保護、CoreText 上の RTL 視覚順）と、
/// `LinkHoverPlacement` の右下定数幅・上端右側占有幅控除を守る。
extension LinkHoverFormatterTests {
  /// `@` 無しの長いサブドメインと空 `userinfo@` でも、通常省略・中盤危険文字省略の双方で
  /// 実ホスト末尾（登録ドメイン）が落ちない。
  func testFittedProtectsRealHostForLongSubdomainAndEmptyUserinfo() {
    let subdomain = LinkHoverFormatter.parse(
      "https://github.com-account-security-check-v2.evil.example/a/b/c/d/e/f/login.html")
    // 実ホスト全体が予算に収まる幅（800pt 窓＋更新トースト相当）では、パス末尾予約より実ホスト完全保持を優先する。
    let fitWide = LinkHoverFormatter.fitted(subdomain, maxTextWidth: 406)
    XCTAssertEqual(
      primaryText(fitWide), "github.com-account-security-check-v2.evil.example",
      "実ホスト全体が収まる幅でパス末尾予約により登録ドメインが落ちない")
    assertFitsWidth(fitWide, maxTextWidth: 406)

    // ホスト自体が収まらない狭幅では、サブドメイン先頭側を畳んで登録ドメイン末尾を残す。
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

    // 中盤に危険文字がある場合も、登録ドメイン末尾と危険トークンの双方を残す。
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

  /// 1 文字合算幅より `CTLine` 実描画幅が大きくなる入力（ロケール非依存の正カーニング列）と
  /// 日本語＋ASCII 混在 URL の双方で、`CTLine` 実幅による省略要否・収束と `\u{XXXX}` 保護を守る。
  func testFittedFitsWithinActualCTLineWidthWhenLineExceedsUnitSum() {
    // `.SFTamil-Regular` の正カーニング対は OS 優先言語に依らず CTLine 実幅が 1 文字合算幅を上回る。
    let expandingRaw =
      "https://example.com/" + String(repeating: "ஆத", count: 16) + "/\u{202E}/"
      + String(repeating: "ஆத", count: 16) + "/end"
    let expanding = LinkHoverFormatter.parse(expandingRaw)
    let sumOfUnits = LinkHoverFormatter.totalWidth(expanding.units)
    XCTAssertGreaterThan(
      expanding.fullTextWidth, sumOfUnits,
      "前提: 実描画 CTLine 幅が 1 文字合算幅を上回る")

    // 1 文字合算幅と実描画幅の中間幅でも無省略素通りせず、実描画幅以内へ収束させる。
    let betweenWidth = (sumOfUnits + expanding.fullTextWidth) / 2
    let fitBetween = LinkHoverFormatter.fitted(expanding, maxTextWidth: betweenWidth)
    XCTAssertTrue(joinedText(fitBetween).contains("…"), "実描画幅超過時は省略を発動する")
    XCTAssertEqual(fitBetween.runs.filter { $0.tone == .unsafe }.map(\.text), ["\\u{202E}"])
    assertFitsWidth(fitBetween, maxTextWidth: betweenWidth)

    // 狭幅省略時でも実描画 CTLine 幅内に収まり、中盤の危険トークンが完全形で残る。
    let narrowWidth: CGFloat = 300
    let fitExpandingNarrow = LinkHoverFormatter.fitted(expanding, maxTextWidth: narrowWidth)
    XCTAssertEqual(fitExpandingNarrow.runs.filter { $0.tone == .unsafe }.map(\.text), ["\\u{202E}"])
    assertFitsWidth(fitExpandingNarrow, maxTextWidth: narrowWidth)

    // 日本語＋ASCII 混在 URL でも、実描画幅境界・狭幅ともに CTLine 幅内へ収め危険トークンを守る。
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

  /// 非空 `rest` を持つ Web URL でスキーム／ホスト省略時にも末尾 `…` が黙って落ちず、
  /// 狭幅＋危険文字混入でも二重省略記号 `"……"` を出力しない。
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

  /// `file://` URL で長い `?query`/`#fragment` があってもファイル名を優先保護し、
  /// 非空ホスト付き `file://<host>/...` ではホスト名とファイル名の双方を保護する。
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

  /// 強 RTL 文字を含む URL（通常・省略後とも）で、CoreText の Bidi レイアウト上コンポーネント間の
  /// 視覚順序が論理順どおり左から右へ保たれる。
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

  /// 下段帯右下退避で自然幅が収まる間はポインタ X 非依存の定数幅を返し、
  /// `.topLeft` 退避時のみ上端右側占有幅を許容幅から控除する。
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

  // MARK: - CoreText 視覚順検証

  /// `LinkHoverChip.attributedText(for:)` の文字列を CoreText で組み、視覚的な左→右のグリフ順から
  /// Bidi 制御文字（LRM / LRI / PDI）を除いた可視文字列を再構成する。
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
