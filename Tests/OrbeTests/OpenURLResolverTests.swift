import AppKit
import GhosttyKit
import UniformTypeIdentifiers
import XCTest

@testable import Orbe

/// `OpenURL`・`UntrustedLink.Target` の HTTP(S) Web URL 委譲境界と、
/// `SurfaceView` の `⌘⌥+クリック` 修飾橋渡し・マウスキャプチャ非改変規則を守る。
///
/// 壊れると何が起きるか。`mailto:` やローカル `.html` が内蔵ブラウザへ誤転送される、
/// `⌘⌥+クリック` の強制外部起動が効かない、またはマウスキャプチャ有効な TUI へ
/// `.option` の落ちた偽マウスイベントが流れて操作が壊れる。
final class OpenURLResolverTests: OrbeTestCase {
  func testSchemeURLPassesThrough() {
    let https = OpenURL.resolve("https://example.com/a?b=1")
    XCTAssertEqual(https.scheme, "https")
    XCTAssertEqual(https.absoluteString, "https://example.com/a?b=1")
    XCTAssertEqual(OpenURL.resolve("mailto:a@example.com").scheme, "mailto")
  }

  func testSchemelessAbsolutePathBecomesFileURL() {
    let url = OpenURL.resolve("/etc/hosts")
    XCTAssertTrue(url.isFileURL)
    XCTAssertEqual(url.path, "/etc/hosts")
  }

  func testTildeExpandsToHome() {
    let home = NSHomeDirectory()
    let url = OpenURL.resolve("~/Documents/file.txt")
    XCTAssertTrue(url.isFileURL)
    XCTAssertEqual(url.path, "\(home)/Documents/file.txt")
  }

  func testBareHostWithoutSchemeIsFilePath() {
    // scheme を持たない "example.com" はファイルパス扱い（誤ってスキーム化しない）。
    XCTAssertTrue(OpenURL.resolve("example.com").isFileURL)
  }

  func testOpenURLRoutesOnlyNonTextHTTPURLsToInjectedHandler() {
    let https = URL(string: "https://docs.orbe.dev/guide")!
    let http = URL(string: "http://localhost:5173/app")!
    let mailto = URL(string: "mailto:dev@orbe.dev")!
    let file = URL(fileURLWithPath: "/tmp/index.html")

    var routed: [URL] = []
    OpenURL.open(kind: .html, url: https, openWebURL: { routed.append($0) })
    OpenURL.open(kind: .unknown, url: http, openWebURL: { routed.append($0) })
    XCTAssertEqual(routed, [https, http])

    XCTAssertFalse(OpenURL.shouldRouteToWebURL(kind: .text, url: https))
    XCTAssertFalse(OpenURL.shouldRouteToWebURL(kind: .html, url: mailto))
    XCTAssertFalse(OpenURL.shouldRouteToWebURL(kind: .html, url: file))
    XCTAssertFalse(OpenURL.shouldRouteToWebURL(kind: .text, url: file))
    // ドットのみの不正ホストは共通ルータで無言ドロップさせず入口で除外する。
    XCTAssertFalse(OpenURL.shouldRouteToWebURL(kind: .html, url: URL(string: "https://./")!))
    XCTAssertFalse(OpenURL.shouldRouteToWebURL(kind: .html, url: URL(string: "https://../")!))
  }

  func testUntrustedLinkTargetRoutesOnlyHTTPURLToInjectedHandler() throws {
    let https = URL(string: "https://example.com/path")!
    let mailto = URL(string: "mailto:user@example.com")!
    let htmlFile = try caseFile("sample.html", "<h1>hi</h1>")

    var routed: [URL] = []
    UntrustedLink.Target.url(https).open(openWebURL: { routed.append($0) })
    XCTAssertEqual(routed, [https])

    // OSC 8 の mailto:・不正ホスト HTTP(S)・ポート 0・ローカル .html（テキスト扱い）・型付きファイル・フォルダは Web ルータへ流さない。
    XCTAssertNil(UntrustedLink.Target.url(mailto).routableWebURL)
    XCTAssertNil(UntrustedLink.Target.url(URL(string: "https://./")!).routableWebURL)
    XCTAssertNil(UntrustedLink.Target.url(URL(string: "http://example.com:0/")!).routableWebURL)
    XCTAssertNil(UntrustedLink.Target.text(htmlFile).routableWebURL)
    XCTAssertNil(UntrustedLink.Target.typed(htmlFile, .pdf).routableWebURL)
    XCTAssertNil(UntrustedLink.Target.folder(htmlFile.deletingLastPathComponent()).routableWebURL)
    if case .allow(let htmlTarget) = UntrustedLink(htmlFile.absoluteString).decision {
      XCTAssertNil(htmlTarget.routableWebURL)
      if case .text(let resolved) = htmlTarget {
        XCTAssertEqual(resolved.lastPathComponent, "sample.html")
      } else {
        XCTFail("ローカル .html は .text として扱う")
      }
    } else {
      XCTFail("ローカル .html は .allow(.text) になる")
    }
  }

  func testSurfaceViewForceExternalModifiersBridgeOnlyExactCommandOption() {
    XCTAssertTrue(SurfaceView.isForceExternalLinkModifiers([.command, .option]))
    XCTAssertTrue(SurfaceView.isForceExternalLinkModifiers([.command, .option, .capsLock]))
    XCTAssertFalse(SurfaceView.isForceExternalLinkModifiers([.command]))
    XCTAssertFalse(SurfaceView.isForceExternalLinkModifiers([.option]))
    XCTAssertFalse(SurfaceView.isForceExternalLinkModifiers([.command, .option, .shift]))
    XCTAssertFalse(SurfaceView.isForceExternalLinkModifiers([.command, .option, .control]))

    XCTAssertTrue(
      SurfaceView.shouldMarkForceExternalClick(captured: false, flags: [.command, .option]))
    XCTAssertFalse(
      SurfaceView.shouldMarkForceExternalClick(captured: true, flags: [.command, .option]))
    XCTAssertFalse(SurfaceView.shouldMarkForceExternalClick(captured: false, flags: [.command]))
    XCTAssertFalse(SurfaceView.shouldMarkForceExternalClick(captured: false, flags: [.option]))
    XCTAssertTrue(
      SurfaceView.isWithinForceExternalClickJitter(
        from: NSPoint(x: 10, y: 10), to: NSPoint(x: 13, y: 10)),
      "3pt 境界の微小移動はクリック手ブレ範囲内")
    XCTAssertFalse(
      SurfaceView.isWithinForceExternalClickJitter(
        from: NSPoint(x: 10, y: 10), to: NSPoint(x: 14, y: 10)),
      "3pt を超える移動はドラッグ扱い")

    let cmdMods = SurfaceView.ghosttyLinkAwareMods(from: [.command])
    let cmdOptMods = SurfaceView.ghosttyLinkAwareMods(from: [.command, .option])
    XCTAssertEqual(cmdOptMods, cmdMods, "⌘⌥ は libghostty のリンク判定向けに ⌘ 単体と同一修飾へ写像される")
    XCTAssertEqual(
      SurfaceView.ghosttyLinkAwareMods(from: [.command, .option, .capsLock]),
      SurfaceView.ghosttyMods(from: [.command, .capsLock]),
      "CapsLock 併用時も ⌘⌥ から .option のみを除いて橋渡しする")
    XCTAssertEqual(
      SurfaceView.ghosttyLinkAwareMods(from: [.option]), SurfaceView.ghosttyMods(from: [.option]),
      "⌥ 単体は変換せず矩形選択・端末挙動を維持する")
    XCTAssertEqual(
      SurfaceView.ghosttyLinkAwareMods(from: [.command, .option, .shift]),
      SurfaceView.ghosttyMods(from: [.command, .option, .shift]),
      "他修飾が混ざる場合は変換しない")
  }

  /// 端末アプリがマウスキャプチャ中は `⌘⌥` の `.option` を削らず生の修飾を渡し、
  /// 静止 `flagsChanged` によるマウス位置送信を抑止し、`lastSentMouseMods` を `nil` に保つ。
  func testSurfaceViewMouseCapturePreservesModifiersAndSuppressesStaticFlagsChanged() throws {
    let window = OrbeWindowFake()
    let dump = try dump(.mouseReport, window: window)
    window.isKey = true
    window.layoutIfNeeded()

    let surface = dump.tab.surface!
    surface.pressedMouseButtons = { 0 }
    let ptr = try XCTUnwrap(surface.surfacePtr)
    XCTAssertTrue(ghostty_surface_mouse_captured(ptr), "前提: 端末アプリがマウスをキャプチャ中")

    let localCenter = NSPoint(x: surface.bounds.midX, y: surface.bounds.midY)
    let winCenter = surface.convert(localCenter, to: nil)
    window.pointer = winCenter
    XCTAssertTrue(window.makeFirstResponder(surface))

    // 1. キャプチャ中の flagsChanged はマウス位置を送らない（直後のキー 'a' が割り込み無しで届く）。
    surface.lastSentMouseMods = GHOSTTY_MODS_SUPER
    let flagsEvent = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .flagsChanged, location: .zero, modifierFlags: [.command, .option],
        timestamp: 0, windowNumber: window.windowNumber, context: nil,
        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58))
    surface.flagsChanged(with: flagsEvent)
    XCTAssertEqual(
      surface.lastSentMouseMods, GHOSTTY_MODS_SUPER, "キャプチャ中の静止 flagsChanged はキャッシュを書き換えない")
    PhysicalKey.a.type(into: surface)
    XCTAssertEqual(
      dump.next(), TtyDumpTab.hex("a"), "マウスキャプチャ中の flagsChanged はマウスレポートを送らない")

    // 2. mouseMoved に ⌘⌥ を渡すと .option（SGR Meta ビット = 8）が削られず届き、lastSentMouseMods が nil になる。
    surface.lastSentMouseMods = GHOSTTY_MODS_SUPER
    let moveEvent = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .mouseMoved, location: winCenter, modifierFlags: [.command, .option],
        timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 1, clickCount: 0, pressure: 0))
    surface.mouseMoved(with: moveEvent)
    XCTAssertNil(surface.lastSentMouseMods, "キャプチャ中は lastSentMouseMods を nil にして解除後再評価させる")
    let moveCode = try parseSGRMouseCode(fromHex: try XCTUnwrap(dump.next()))
    XCTAssertEqual(moveCode.suffix, "M")
    XCTAssertNotEqual(moveCode.button & 8, 0, "mouseMoved で .option（Meta ビット）が削られない")

    // 3. mouseDown / mouseUp に ⌘⌥ を渡しても .option がそのまま届き、leftMouseDownForceExternal も立たない。
    let downEvent = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: winCenter, modifierFlags: [.command, .option],
        timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 2, clickCount: 1, pressure: 1))
    surface.mouseDown(with: downEvent)
    XCTAssertFalse(
      surface.leftMouseDownForceExternal, "マウスキャプチャ中の mouseDown では強制外部フラグを立てない")
    let downCode = try parseSGRMouseCode(fromHex: try XCTUnwrap(dump.next()))
    XCTAssertEqual(downCode.suffix, "M")
    XCTAssertEqual(downCode.button & 3, 0, "左ボタン press")
    XCTAssertNotEqual(downCode.button & 8, 0, "mouseDown で .option（Meta ビット）が削られない")

    let upEvent = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseUp, location: winCenter, modifierFlags: [.command, .option],
        timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 3, clickCount: 1, pressure: 0))
    surface.mouseUp(with: upEvent)
    XCTAssertNil(surface.lastSentMouseMods)
    let upCode = try parseSGRMouseCode(fromHex: try XCTUnwrap(dump.next()))
    XCTAssertEqual(upCode.suffix, "m")
    XCTAssertEqual(upCode.button & 3, 0, "左ボタン release")
    XCTAssertNotEqual(upCode.button & 8, 0, "mouseUp で .option（Meta ビット）が削られない")
  }

  private func parseSGRMouseCode(fromHex hex: String) throws -> (button: Int, suffix: Character) {
    var bytes: [UInt8] = []
    var idx = hex.startIndex
    while idx < hex.endIndex {
      let next = hex.index(idx, offsetBy: 2)
      bytes.append(try XCTUnwrap(UInt8(hex[idx..<next], radix: 16)))
      idx = next
    }
    let decoded = try XCTUnwrap(String(bytes: bytes, encoding: .utf8))
    XCTAssertTrue(decoded.hasPrefix("\u{1b}[<"), "SGR マウスシーケンスであること: \(decoded)")
    let body = decoded.dropFirst(3)
    let suffix = try XCTUnwrap(body.last)
    let buttonText = try XCTUnwrap(body.dropLast().split(separator: ";").first)
    return (try XCTUnwrap(Int(buttonText)), suffix)
  }
}
