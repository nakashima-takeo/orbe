import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

@MainActor
final class EditorLineMarksTests: OrbeTestCase {
  let style = EditorStyle.make()
  var cell: CGFloat { (" " as NSString).size(withAttributes: [.font: style.font]).width }
  var bodyX: CGFloat { style.gutterWidth + style.marks.gutterWidth }
  func rowMidY(_ line: Int) -> CGFloat {
    style.topInset + CGFloat(line - 1) * style.lineHeight + style.lineHeight / 2
  }

  struct Hosted {
    let session: EditorSession
    let document: EditorDocument
    let ground: Ground
  }

  func host(_ text: String) throws -> Hosted {
    let url = try caseFile("marks-\(UUID().uuidString).swift", text)
    let session = EditorSession(
      surfaces: EditorSurfaces(
        queriesRoot: Bundle(for: Self.self).bundleURL.deletingLastPathComponent(),
        style: EditorStyle.unwrapped),
      defaultScreen: .files)
    let document = try session.open(url, as: .pinned)
    let ground = Ground(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    document.surface.placeView.frame = ground.bounds
    ground.addSubview(document.surface.placeView)
    let window = OrbeWindowFake(
      contentRect: ground.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = ground
    ground.layoutSubtreeIfNeeded()
    holdUntilTestEnds(window)
    waitDrawn {
      try stride(from: self.bodyX, to: self.bodyX + 24 * self.cell, by: 1).contains {
        !self.isBlack(try self.rgb(ground, $0, self.rowMidY(1)))
      }
    }
    return Hosted(session: session, document: document, ground: ground)
  }

  final class Ground: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
      NSColor.black.setFill()
      bounds.fill()
    }
  }

  func rgb(_ view: NSView, _ x: CGFloat, _ y: CGFloat) throws -> [Int] {
    let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    let scale = CGFloat(rep.pixelsWide) / view.bounds.width
    let color = try XCTUnwrap(
      rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.deviceRGB))
    return [color.redComponent, color.greenComponent, color.blueComponent].map { Int($0 * 255) }
  }

  func isBlack(_ rgb: [Int]) -> Bool { rgb.allSatisfy { $0 <= 3 } }

  func waitDrawn(
    _ condition: @escaping () throws -> Bool, file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(until: { (try? condition()) ?? false }, timeout: 5, "描かれる", file: file, line: line)
  }

  func testDecorationsFollowHorizontalScrolling() throws {
    let long = String(repeating: "x", count: 100) + "  " + String(repeating: "x", count: 100)
    let hosted = try host("a\n  b  c \(long)\n")
    let ground = hosted.ground
    let document = hosted.document
    let surface = try engine(document)
    let dot = bodyX + 3.5 * cell
    waitDrawn { !self.isBlack(try self.rgb(ground, dot, self.rowMidY(2))) }

    let shift = 3 * cell
    surface.scroll(toX: shift)
    XCTAssertEqual(surface.scrollPosition.x, shift, accuracy: 1e-9, "前提: 横の範囲が測られていて、3 桁送れた")
    waitDrawn {
      try !self.isBlack(self.rgb(ground, dot - shift, self.rowMidY(2)))
        && self.isBlack(self.rgb(ground, dot, self.rowMidY(2)))
    }

    surface.scroll(toX: 100 * cell)
    waitDrawn { !self.isBlack(try self.rgb(ground, self.bodyX + 7.5 * self.cell, self.rowMidY(2))) }
    XCTAssertTrue(isBlack(try rgb(ground, dot, rowMidY(1))), "短い行の右は地")
    surface.scroll(toX: 0)
    waitDrawn { !self.isBlack(try self.rgb(ground, dot, self.rowMidY(2))) }
  }

}
