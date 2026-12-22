import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// `LinkHoverFormatter`（URL の 2 トーン分解・結合文字境界・不可視文字可視化・構造保護の中央省略）、
/// `LinkHoverChip.attributedText`（LTR 固定と危険ラン装飾）、`LinkHoverPlacement`（ポインタ回避と
/// 更新トースト非重複の配置計算）を守る。
///
/// 壊れると何が起きるか。偽装 `userinfo@` や結合文字で偽ホストが主色強調される、不可視・Bidi 文字が
/// 省略に隠れる、長い URL の省略で実ホスト名やファイル名が消える、強 RTL 先頭 URL の並びが反転する、
/// ホバーチップがポインタや更新トーストと重なる。
final class LinkHoverFormatterTests: OrbeTestCase {
  /// Web URL はスキームを `.muted`、`userinfo@` とパス以降を `.secondary`、実ホスト名（ポート含む）のみを
  /// `.primary` とし、実ホストが空の壊れた形式は全体を `.primary`（`.other`）へ落とす。
  func testParseWebURLHighlightsOnlyRealHostAndSeparatesUserinfo() {
    let normal = LinkHoverFormatter.parse(
      "https://github.com/nakashima-takeo/orbe/pull/608?plain=1#L10")
    XCTAssertFalse(normal.hasUnsafe)
    XCTAssertEqual(
      normal.runs,
      [
        .init(text: "https://", tone: .muted),
        .init(text: "github.com", tone: .primary),
        .init(text: "/nakashima-takeo/orbe/pull/608?plain=1#L10", tone: .secondary),
      ])

    let spoofed = LinkHoverFormatter.parse("HTTPS://a@github.com@evil.example:8443/login")
    XCTAssertEqual(
      spoofed.runs,
      [
        .init(text: "HTTPS://", tone: .muted),
        .init(text: "a@github.com@", tone: .secondary),
        .init(text: "evil.example:8443", tone: .primary),
        .init(text: "/login", tone: .secondary),
      ])

    for broken in ["https:///foo", "https://user@/foo"] {
      let display = LinkHoverFormatter.parse(broken)
      XCTAssertEqual(display.kind, .other, broken)
      XCTAssertEqual(display.runs, [.init(text: broken, tone: .primary)], broken)
    }
  }

  /// ASCII 構文区切り（`://`・`/`・`@`）直後に可視結合文字が続いても書記素結合に引きずられず、
  /// 真のホスト名・スキーム・ファイル名境界を保つ。
  func testParseDelimitsASCIISeparatorsAcrossCombiningMarks() {
    // `/` 直後の結合アクセントで `/` を見落とすと、後続 `@github.com` が実ホストとして誤強調される。
    let pathSpoof = LinkHoverFormatter.parse("https://evil.example/\u{0301}path@github.com")
    XCTAssertFalse(pathSpoof.hasUnsafe)
    XCTAssertEqual(primaryText(pathSpoof), "evil.example")
    XCTAssertEqual(
      pathSpoof.runs,
      [
        .init(text: "https://", tone: .muted),
        .init(text: "evil.example", tone: .primary),
        .init(text: "/\u{0301}path@github.com", tone: .secondary),
      ])

    let atSpoof = LinkHoverFormatter.parse("https://github.com@\u{0301}evil.example/login")
    XCTAssertEqual(primaryText(atSpoof), "\u{0301}evil.example")
    XCTAssertEqual(
      atSpoof.runs.first(where: { $0.tone == .secondary })?.text, "github.com@")

    let schemeBoundary = LinkHoverFormatter.parse("https://\u{0301}evil.example/a")
    XCTAssertEqual(schemeBoundary.runs.first, .init(text: "https://", tone: .muted))
    XCTAssertEqual(primaryText(schemeBoundary), "\u{0301}evil.example")

    let remoteFile = LinkHoverFormatter.parse("file://\u{0301}/etc/passwd")
    XCTAssertEqual(
      remoteFile.runs,
      [
        .init(text: "file://", tone: .muted),
        .init(text: "\u{0301}/etc/", tone: .secondary),
        .init(text: "passwd", tone: .primary),
      ])

    let filePath = LinkHoverFormatter.parse("file:///Users/a/\u{0301}secret")
    XCTAssertEqual(
      filePath.runs,
      [
        .init(text: "file:///", tone: .muted),
        .init(text: "Users/a/", tone: .secondary),
        .init(text: "\u{0301}secret", tone: .primary),
      ])
  }

  /// `file://` はファイル名（ディレクトリ URL は末尾セグメント）を `.primary`・別ホストを `.secondary`・
  /// クエリ／フラグメントを `.muted` とし、その他スキームと裸パスは書き換えや `~` 展開を行わず生文字列のまま `.primary` にする。
  func testParseFileURLAndOtherURLsWithoutRewriting() {
    let local = LinkHoverFormatter.parse(
      "file:///Users/a/docs/readme.md?theme=dark#top")
    XCTAssertEqual(
      local.runs,
      [
        .init(text: "file:///", tone: .muted),
        .init(text: "Users/a/docs/", tone: .secondary),
        .init(text: "readme.md", tone: .primary),
        .init(text: "?theme=dark#top", tone: .muted),
      ])

    let remote = LinkHoverFormatter.parse("FILE://other-host/var/log/app.log")
    XCTAssertEqual(
      remote.runs,
      [
        .init(text: "FILE://", tone: .muted),
        .init(text: "other-host/var/log/", tone: .secondary),
        .init(text: "app.log", tone: .primary),
      ])

    let directory = LinkHoverFormatter.parse("file:///Users/a/project/")
    XCTAssertEqual(
      directory.runs,
      [
        .init(text: "file:///", tone: .muted),
        .init(text: "Users/a/", tone: .secondary),
        .init(text: "project/", tone: .primary),
      ])

    let rootFile = LinkHoverFormatter.parse("file:///foo.txt")
    XCTAssertEqual(
      rootFile.runs,
      [.init(text: "file:///", tone: .muted), .init(text: "foo.txt", tone: .primary)])

    let rootOnly = LinkHoverFormatter.parse("file://host/?q=1")
    XCTAssertEqual(rootOnly.kind, .other)
    XCTAssertEqual(
      rootOnly.runs,
      [
        .init(text: "file://", tone: .muted),
        .init(text: "host/", tone: .primary),
        .init(text: "?q=1", tone: .muted),
      ])

    for raw in [
      "file://foo", "mailto:security@orbe.dev", "vscode://file/tmp/a",
      "Sources/Orbe/App.swift", "~/notes.md",
    ] {
      let display = LinkHoverFormatter.parse(raw)
      XCTAssertEqual(display.kind, .other, raw)
      XCTAssertEqual(display.runs, [.init(text: raw, tone: .primary)], raw)
    }
  }

  /// 不可視・Bidi・制御・改行・埋込 NUL 文字は `\u{XXXX}` の独立 `.unsafe` ランへ変換し、
  /// 可視の非 ASCII 文字は通常文字のまま保つ。
  func testParseEscapesUnsafeCharactersAndPreservesVisibleNonASCII() {
    let raw = "https://evil.example/a\u{202E}b\u{200B}\n\0end"
    let display = LinkHoverFormatter.parse(raw)
    XCTAssertTrue(display.hasUnsafe)
    let unsafeRuns = display.runs.filter { $0.tone == .unsafe }.map(\.text)
    XCTAssertEqual(unsafeRuns, ["\\u{202E}", "\\u{200B}", "\\u{000A}", "\\u{0000}"])
    XCTAssertEqual(
      joinedText(display),
      "https://evil.example/a\\u{202E}b\\u{200B}\\u{000A}\\u{0000}end")

    let visible = LinkHoverFormatter.parse("https://example.com/日本語/パス")
    XCTAssertFalse(visible.hasUnsafe)
    XCTAssertEqual(joinedText(visible), "https://example.com/日本語/パス")
  }

  /// 表示用 `AttributedString` は先頭が強 RTL 文字でも先頭に LRM（`\u{200E}`）を前置し、
  /// 通常ランを区切りごとに LRI…PDI＋LRM で隔離しつつ `.unsafe` ランにのみ背景塗りを付ける。
  func testAttributedTextForcesLTRAndMarksOnlyUnsafeRuns() throws {
    let parsed = LinkHoverFormatter.parse("שלום/path/file.txt\u{200B}end")
    let attributed = LinkHoverChip.attributedText(for: parsed.display)
    let text = String(attributed.characters)

    XCTAssertEqual(text.unicodeScalars.first, Unicode.Scalar(0x200E), "先頭へ LRM を前置する")
    let bidiControls: Set<UInt32> = [0x200E, 0x2066, 0x2069]
    let visible = String(text.unicodeScalars.filter { !bidiControls.contains($0.value) })
    XCTAssertEqual(visible, "שלום/path/file.txt\\u{200B}end")
    XCTAssertTrue(text.unicodeScalars.contains { $0.value == 0x2066 }, "通常セグメントを LRI で隔離する")
    XCTAssertTrue(text.unicodeScalars.contains { $0.value == 0x2069 }, "通常セグメントを PDI で閉じる")

    let bgRuns = attributed.runs.filter { $0.backgroundColor != nil }
    XCTAssertEqual(bgRuns.count, 1, "危険トークンだけに背景塗りが付く")
    let unsafeRun = try XCTUnwrap(bgRuns.first)
    XCTAssertEqual(String(attributed[unsafeRun.range].characters), "\\u{200B}")
    XCTAssertTrue(
      attributed.runs.contains { $0.backgroundColor == nil && $0.foregroundColor != nil },
      "通常ランには背景塗りを付けない")
  }

  /// 許容幅内は無省略・0 以下は空とし、超過時は Web 実ホスト・`file://` ファイル名・その他 URL の前後を
  /// 保護しながら許容幅以内へ中央省略する。
  func testFittedProtectsWebHostFileNameAndOtherEndsWithinWidth() {
    let short = LinkHoverFormatter.parse("https://example.com/a")
    XCTAssertEqual(LinkHoverFormatter.fitted(short, maxTextWidth: 400), short.display)
    XCTAssertTrue(LinkHoverFormatter.fitted(short, maxTextWidth: 0).runs.isEmpty)

    let maxWidth: CGFloat = 260
    let longWeb = LinkHoverFormatter.parse(
      "https://github.com/nakashima-takeo/orbe/blob/main/"
        + "Sources/Orbe/Core/Terminal/UntrustedLink.swift?plain=1#L140-L185")
    let fittedWeb = LinkHoverFormatter.fitted(longWeb, maxTextWidth: maxWidth)
    XCTAssertTrue(joinedText(fittedWeb).contains("…"))
    XCTAssertEqual(primaryText(fittedWeb), "github.com", "Web URL は実ホストを保護する")
    XCTAssertTrue(joinedText(fittedWeb).hasSuffix("#L140-L185"), "末尾も判別できる")
    assertFitsWidth(fittedWeb, maxTextWidth: maxWidth)

    let longFile = LinkHoverFormatter.parse(
      "file:///Users/nakashimatakeo/github/agent-harness/deep/nested/mock/orbe-harness.html")
    let fittedFile = LinkHoverFormatter.fitted(longFile, maxTextWidth: maxWidth)
    XCTAssertTrue(joinedText(fittedFile).contains("…"))
    XCTAssertEqual(primaryText(fittedFile), "orbe-harness.html", "file:// はファイル名を保護する")
    XCTAssertTrue(joinedText(fittedFile).hasPrefix("file:///"), "先頭側も残る")
    assertFitsWidth(fittedFile, maxTextWidth: maxWidth)

    let longOther = LinkHoverFormatter.parse(
      "Sources/Orbe/Features/Workspace/LongDirectoryName/AnotherSegment/TargetFile.swift")
    let fittedOther = LinkHoverFormatter.fitted(longOther, maxTextWidth: maxWidth)
    XCTAssertTrue(joinedText(fittedOther).contains("…"))
    XCTAssertTrue(joinedText(fittedOther).hasPrefix("Sources/"))
    XCTAssertTrue(joinedText(fittedOther).hasSuffix("TargetFile.swift"))
    assertFitsWidth(fittedOther, maxTextWidth: maxWidth)
  }

  /// 長い囮 `userinfo@` を含む Web URL を狭幅へ省略しても `userinfo` 側を優先省略し、
  /// 真の遷移先ホスト名と省略域内の危険文字の双方を残す。
  func testFittedProtectsRealHostWhenLongUserinfoOverflows() {
    let maxWidth: CGFloat = 280
    let spoof = LinkHoverFormatter.parse(
      "https://github.com-login-verify-session-token-1234567890@evil.example/docs/readme.md")
    let fitted = LinkHoverFormatter.fitted(spoof, maxTextWidth: maxWidth)
    XCTAssertEqual(primaryText(fitted), "evil.example", "長い userinfo@ に押されて実ホストが消えない")
    XCTAssertTrue(joinedText(fitted).contains("@evil.example"))
    assertFitsWidth(fitted, maxTextWidth: maxWidth)

    let unsafeInUserinfo = LinkHoverFormatter.parse(
      "https://github.com-login-\u{202E}-verify-session-token-1234567890@evil.example/docs/readme.md"
    )
    let fittedUserUnsafe = LinkHoverFormatter.fitted(unsafeInUserinfo, maxTextWidth: maxWidth)
    XCTAssertEqual(primaryText(fittedUserUnsafe), "evil.example")
    XCTAssertEqual(
      fittedUserUnsafe.runs.filter { $0.tone == .unsafe }.map(\.text), ["\\u{202E}"])
    assertFitsWidth(fittedUserUnsafe, maxTextWidth: maxWidth)

    let unsafeInPath = LinkHoverFormatter.parse(
      "https://github.com-login-verify-session-token-1234567890@evil.example/"
        + "very/long/middle/\u{202E}hidden/segment/readme.md")
    let fittedPathUnsafe = LinkHoverFormatter.fitted(unsafeInPath, maxTextWidth: maxWidth)
    XCTAssertEqual(primaryText(fittedPathUnsafe), "evil.example")
    XCTAssertEqual(
      fittedPathUnsafe.runs.filter { $0.tone == .unsafe }.map(\.text), ["\\u{202E}"])
    assertFitsWidth(fittedPathUnsafe, maxTextWidth: maxWidth)
  }

  /// 省略境界が `\u{XXXX}` に掛かってもトークンを途中で切断せず、中盤にのみ危険文字がある長文でも
  /// 省略外へ露出させる。
  func testFittedNeverSplitsUnsafeTokenAndSurfacesMiddleUnsafe() {
    let web = LinkHoverFormatter.parse(
      "https://github.com/nakashima-takeo/orbe/blob/main/"
        + "Sources/\u{202E}hidden/Core/Terminal/UntrustedLink.swift#L140")
    for width in stride(from: CGFloat(140), through: CGFloat(320), by: 20) {
      let fitted = LinkHoverFormatter.fitted(web, maxTextWidth: width)
      let unsafeRuns = fitted.runs.filter { $0.tone == .unsafe }
      XCTAssertEqual(unsafeRuns.map(\.text), ["\\u{202E}"], "width=\(width) で中盤の危険文字が完全形で露出する")
      XCTAssertFalse(
        fitted.runs.filter { $0.tone != .unsafe }.contains { $0.text.contains("\\u{") },
        "危険トークンが通常ランへ分断されない")
      assertFitsWidth(fitted, maxTextWidth: width)
    }

    let file = LinkHoverFormatter.parse(
      "file:///Users/nakashimatakeo/very/long/\u{202E}hidden/middle/path/orbe-harness.html")
    let fittedFile = LinkHoverFormatter.fitted(file, maxTextWidth: 260)
    XCTAssertEqual(fittedFile.runs.filter { $0.tone == .unsafe }.map(\.text), ["\\u{202E}"])
    XCTAssertTrue(primaryText(fittedFile).contains("orbe-harness.html"))
    assertFitsWidth(fittedFile, maxTextWidth: 260)
  }

  /// 配置は既定左下とし、下段帯のポインタ重複時は空き幅に応じて右下（左右狭幅や下端右側占有ありでは左上）へ
  /// 退避し、下端右側占有ありのときはその領域へ重ねない。
  func testPlacementAvoidsLowerLeftPointerAndRespectsToast() {
    let viewport = CGSize(width: 800, height: 500)
    let fullMax = viewport.width - LinkHoverPlacement.inset * 2
    let toastReserved = UpdateToastView.linkHoverReservedTrailing
    let toastLeftCap = viewport.width - LinkHoverPlacement.inset - toastReserved

    // 1. 下端右側占有なし: 下段帯外は既定左下、下段帯の左寄りは右下退避、右寄りは左下維持、極狭は左上。
    let normal = LinkHoverPlacement.resolve(
      pointer: NSPoint(x: 100, y: 120), viewportSize: viewport,
      estimatedChipWidth: 500)
    XCTAssertEqual(normal, .init(corner: .bottomLeft, maxWidth: fullMax))

    let retreatRight = LinkHoverPlacement.resolve(
      pointer: NSPoint(x: 100, y: 20), viewportSize: viewport,
      estimatedChipWidth: 500)
    XCTAssertEqual(retreatRight.corner, .bottomRight)
    XCTAssertLessThanOrEqual(
      retreatRight.maxWidth,
      viewport.width - LinkHoverPlacement.inset - 100 - LinkHoverPlacement.avoidanceMarginX)

    let keepLeftCapped = LinkHoverPlacement.resolve(
      pointer: NSPoint(x: 500, y: 20), viewportSize: viewport,
      estimatedChipWidth: 600)
    XCTAssertEqual(keepLeftCapped.corner, .bottomLeft)
    XCTAssertLessThanOrEqual(
      keepLeftCapped.maxWidth, 500 - LinkHoverPlacement.inset - LinkHoverPlacement.avoidanceMarginX)

    let narrowCenter = LinkHoverPlacement.resolve(
      pointer: NSPoint(x: 200, y: 20), viewportSize: CGSize(width: 400, height: 500),
      estimatedChipWidth: 500)
    XCTAssertEqual(narrowCenter.corner, .topLeft)

    // 2. 更新トースト等による下端右側占有あり: 余裕があれば左下を占有手前で制限、狭幅・左下重複時は左上へ退避。
    let withToast = LinkHoverPlacement.resolve(
      pointer: NSPoint(x: 400, y: 200), viewportSize: viewport,
      estimatedChipWidth: 500, bottomTrailingReserved: toastReserved)
    XCTAssertEqual(withToast, .init(corner: .bottomLeft, maxWidth: toastLeftCap))

    let narrowWithToastLong = LinkHoverPlacement.resolve(
      pointer: NSPoint(x: 300, y: 200), viewportSize: CGSize(width: 600, height: 500),
      estimatedChipWidth: 500, bottomTrailingReserved: toastReserved)
    XCTAssertEqual(narrowWithToastLong.corner, .topLeft)

    let narrowWithToastShort = LinkHoverPlacement.resolve(
      pointer: NSPoint(x: 300, y: 200), viewportSize: CGSize(width: 600, height: 500),
      estimatedChipWidth: 180, bottomTrailingReserved: toastReserved)
    XCTAssertEqual(narrowWithToastShort.corner, .bottomLeft)

    let pointerWithToast = LinkHoverPlacement.resolve(
      pointer: NSPoint(x: 100, y: 20), viewportSize: viewport,
      estimatedChipWidth: 500, bottomTrailingReserved: toastReserved)
    XCTAssertEqual(pointerWithToast.corner, .topLeft)
  }

  // MARK: - 補助

  func joinedText(_ parsed: LinkHoverFormatter.Parsed) -> String {
    joinedText(parsed.display)
  }

  func joinedText(_ display: LinkHoverDisplay) -> String {
    display.runs.map(\.text).joined()
  }

  func primaryText(_ parsed: LinkHoverFormatter.Parsed) -> String {
    primaryText(parsed.display)
  }

  func primaryText(_ display: LinkHoverDisplay) -> String {
    display.runs.filter { $0.tone == .primary }.map(\.text).joined()
  }

  func assertFitsWidth(
    _ display: LinkHoverDisplay, maxTextWidth: CGFloat,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let actualWidth = LinkHoverFormatter.measuredTextWidth(for: display.runs)
    XCTAssertLessThanOrEqual(
      actualWidth, maxTextWidth,
      "省略後の実描画幅（CTLine）が許容幅を超えない", file: file, line: line)
  }
}
