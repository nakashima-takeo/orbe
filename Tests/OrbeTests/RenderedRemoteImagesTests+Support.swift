import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension RenderedRemoteImagesTests {
  /// 接続を数えるサーバーに向けた画像。
  struct RemoteImage {
    let name: String
    private let server: ConnectionCounter

    init(_ name: String) throws {
      self.name = name
      server = try ConnectionCounter()
    }

    var url: String { "https://127.0.0.1:\(server.port)/a.png" }
    var markdown: String { "\n\n![\(name)](\(url))\n" }
    var connections: Int { server.connections }
    var isRequested: Bool { connections > 0 }

    /// この画像を外観 `scheme`（`light` か `dark`）で出す `source`。
    func source(for scheme: String) -> String {
      "<source media=\"(prefers-color-scheme: \(scheme))\" srcset=\"\(url)\">"
    }
  }

  /// `images` のうち、接続の届いた画像の名前。
  func requested(_ images: [RemoteImage]) -> [String] {
    images.filter(\.isRequested).map(\.name)
  }

  /// `images` のうち、`body` の間に新しい接続の届いた画像の名前。新しい接続の数は比べない。1 回の要求で何回つなぐかは、WebKit が決める。
  func requested(
    _ images: [RemoteImage], in hosted: HostedRendered, by body: () throws -> Void
  ) throws -> [String] {
    let before = images.map(\.connections)
    try body()
    try hosted.awaitLaterImages()
    return zip(images, before).filter { $0.connections > $1 }.map(\.0.name)
  }

  /// 文書 `document` の本文を `text` に替える。
  func write(_ text: String, to document: EditorDocument) {
    document.surface.selectedRange = NSRange(location: 0, length: document.text.length)
    document.surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: text)
  }

  func append(_ text: String, to document: EditorDocument) {
    document.surface.selectedRange = NSRange(location: document.text.length, length: 0)
    document.surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: text)
  }

  /// 押すのを待っている画像の枠が、上から `names` になるまで待つ。
  func waitHeld(
    _ names: [String], in hosted: HostedRendered, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    var held: [String]?
    let isHeld = try waitUntil(10) {
      let found = try hosted.view.run(
        "return [...document.querySelectorAll('[role=button]')].map((frame) => frame.textContent)")
      held = found as? [String]
      return held == names
    }
    XCTAssertTrue(isHeld, "押すのを待つ枠は \(names) のはず（実際は \(held ?? [])）", file: file, line: line)
  }

  /// 画像 `name` の枠を押し、後から置いた画像の接続が届くまで待つ。
  func press(
    _ name: String, in hosted: HostedRendered, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let pressed = try hosted.view.run(
      """
      const frame = [...document.querySelectorAll("[role=button]")]
        .find((frame) => frame.textContent === name);
      frame?.click();
      return Boolean(frame);
      """, ["name": name])
    XCTAssertEqual(pressed as? Bool, true, "「\(name)」の枠が在る", file: file, line: line)
    try hosted.awaitLaterImages()
  }
}
