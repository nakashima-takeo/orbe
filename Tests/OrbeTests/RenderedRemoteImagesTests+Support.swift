import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension RenderedRemoteImagesTests {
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

    func source(for scheme: String) -> String {
      "<source media=\"(prefers-color-scheme: \(scheme))\" srcset=\"\(url)\">"
    }
  }

  func requested(_ images: [RemoteImage]) -> [String] {
    images.filter(\.isRequested).map(\.name)
  }

  func requested(
    _ images: [RemoteImage], in hosted: HostedRendered, by body: () throws -> Void
  ) throws -> [String] {
    let before = images.map(\.connections)
    try body()
    try hosted.awaitLaterImages()
    return zip(images, before).filter { $0.connections > $1 }.map(\.0.name)
  }

  func write(_ text: String, to document: EditorDocument) {
    document.surface.selectedRange = NSRange(location: 0, length: document.text.length)
    document.surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: text)
  }

  func append(_ text: String, to document: EditorDocument) {
    document.surface.selectedRange = NSRange(location: document.text.length, length: 0)
    document.surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: text)
  }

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
