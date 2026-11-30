import AppKit
import GhosttyKit
import XCTest

@testable import Orbe

/// `OpenURL`・`UntrustedLink.Target` の HTTP(S) Web URL 委譲境界と、
/// `SurfaceView` の `⌘⌥+クリック` 修飾橋渡し規則を守る。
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

    // OSC 8 の mailto:・不正ホスト HTTP(S)・ポート 0・ローカル .html（テキスト扱い）・フォルダは Web ルータへ流さない。
    XCTAssertNil(UntrustedLink.Target.url(mailto).routableWebURL)
    XCTAssertNil(UntrustedLink.Target.url(URL(string: "https://./")!).routableWebURL)
    XCTAssertNil(UntrustedLink.Target.url(URL(string: "http://example.com:0/")!).routableWebURL)
    XCTAssertNil(UntrustedLink.Target.text(htmlFile).routableWebURL)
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
    XCTAssertEqual(UntrustedLink("mailto:user@example.com").decision, .allow(.url(mailto)))
  }

  func testSurfaceViewForceExternalModifiersBridgeOnlyExactCommandOption() {
    let view = SurfaceView(frame: NSRect(x: 0, y: 0, width: 400, height: 200), cwd: "/tmp")

    XCTAssertTrue(SurfaceView.isForceExternalLinkModifiers([.command, .option]))
    XCTAssertFalse(SurfaceView.isForceExternalLinkModifiers([.command]))
    XCTAssertFalse(SurfaceView.isForceExternalLinkModifiers([.option]))
    XCTAssertFalse(SurfaceView.isForceExternalLinkModifiers([.command, .option, .shift]))
    XCTAssertFalse(SurfaceView.isForceExternalLinkModifiers([.command, .option, .control]))

    let cmdMods = view.ghosttyLinkAwareMods([.command])
    let cmdOptMods = view.ghosttyLinkAwareMods([.command, .option])
    XCTAssertEqual(cmdOptMods, cmdMods, "⌘⌥ は libghostty のリンク判定向けに ⌘ 単体と同一修飾へ写像される")
    XCTAssertEqual(
      view.ghosttyLinkAwareMods([.option]), view.ghosttyMods([.option]),
      "⌥ 単体は変換せず矩形選択・端末挙動を維持する")
    XCTAssertEqual(
      view.ghosttyLinkAwareMods([.command, .option, .shift]),
      view.ghosttyMods([.command, .option, .shift]),
      "他修飾が混ざる場合は変換しない")
  }
}
