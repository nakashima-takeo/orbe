import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class MetalTextSurfaceTests: EngineTestCase {
  private func lines(_ count: Int, width: Int = 10) -> String {
    (0..<count).map { "line \($0) " + String(repeating: "x", count: width) }.joined(separator: "\n")
      + "\n"
  }

  func testViewportIsTheFirstVisibleLineAndTheVisibleLineCount() throws {
    let opened = try open(lines(300), size: CGSize(width: 800, height: 604))
    opened.surface.scroll(toFirstLine: 50.25)
    let viewport = opened.surface.viewport
    XCTAssertEqual(viewport.top, RowPosition(line: 50))
    XCTAssertEqual(viewport.visibleLines, 600.0 / 18, accuracy: 1e-9, "上端の余白を除いた高さ")
    XCTAssertEqual(opened.surface.viewportLines.first, 50.25, accuracy: 1e-9)
  }

  func testRevealMinimallyMovesOnlyAsFarAsNeeded() throws {
    let opened = try open(
      lines(100, width: 300), size: CGSize(width: 800, height: 604), wraps: false)
    let text = opened.document.text
    let target = text.lineStart(10) + 280
    opened.surface.reveal(NSRange(location: target, length: 1), policy: .minimal)
    XCTAssertEqual(opened.surface.viewport.top, RowPosition(line: 0), "縦は見えているので動かない")
    _ = opened.surface.snapshot()
    pumpMain(
      until: { opened.surface.hiddenColumns > 0 }, "横は描画スレッドが行を組んで寄せる")
    let columns = opened.surface
    XCTAssertLessThanOrEqual(281, columns.hiddenColumns + columns.visibleColumns + 0.5)
    opened.surface.reveal(NSRange(location: text.lineStart(80), length: 0), policy: .minimal)
    _ = opened.surface.snapshot()
    pumpMain(until: { opened.surface.hiddenColumns == 0 }, "行頭へ戻る")
    XCTAssertGreaterThan(opened.surface.viewportLines.first, 40, "下の行が見えるまで送る")
  }

  func testRevealCenterPlacesTheLineInTheMiddle() throws {
    let opened = try open(lines(300), size: CGSize(width: 800, height: 604))
    opened.surface.reveal(
      NSRange(location: opened.document.text.lineStart(150), length: 0), policy: .center)
    let (first, visible) = opened.surface.viewportLines
    XCTAssertEqual(first + visible / 2, 150.5, accuracy: 0.01)
  }

  func testWheelEventNotifiesTheViewportSynchronously() throws {
    let opened = try open(lines(300), size: CGSize(width: 800, height: 604))
    var notified = 0
    opened.document.onViewportChange = { notified += 1 }
    let event = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: SyntheticInput.source, units: .pixel, wheelCount: 1, wheel1: -90,
        wheel2: 0,
        wheel3: 0))
    opened.surface.placed.view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
    XCTAssertEqual(notified, 1)
    XCTAssertEqual(opened.surface.viewportLines.first, 5, accuracy: 1e-9)
  }

  func testReplaceAllReachesTheDocument() throws {
    let opened = try open("0123456789\n")
    opened.surface.selectedRange = NSRange(location: 9, length: 0)
    opened.surface.replaceAll(with: "abc\n")
    XCTAssertEqual(opened.document.text.substring(NSRange(location: 0, length: 4)), "abc\n")
    XCTAssertEqual(opened.surface.drawn.content?.version, opened.document.version)
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 4, length: 0))
  }

  func testReplaceAllDrawsTheNewTextAsAFreshOpenDoes() throws {
    let old = (0..<30).map { "let value\($0) = \($0)" }
    var new = old
    new[3] = "let changed = \"three\""
    new.insert(contentsOf: ["// inserted", "// lines"], at: 10)
    new.remove(at: 20)
    let opened = try open(old.joined(separator: "\n") + "\n", size: CGSize(width: 400, height: 300))
    _ = opened.surface.snapshot()
    opened.surface.replaceAll(with: new.joined(separator: "\n") + "\n")
    XCTAssertTrue(opened.document.waitUntilCaughtUp())
    let fresh = try open(new.joined(separator: "\n") + "\n", size: CGSize(width: 400, height: 300))
    let replaced = try shoot(opened).bytes
    XCTAssertTrue(replaced == (try shoot(fresh).bytes), "開き直したのと同じ絵")
  }

  func testAppearanceChangeRecolorsTheText() throws {
    var style = Self.style()
    style.textColor = NSColor(name: nil) {
      $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .white : .black
    }
    let opened = try open("value value value\n", name: "a.txt", style: style)
    let column = Int(opened.surface.config.columnWidth(lineCount: 2) * 2)
    let right = Int(opened.surface.surfaceLayout.text.maxX * 2)
    func textInk() throws -> [UInt8] {
      let (bytes, width) = try shoot(opened)
      return stride(from: 0, to: bytes.count, by: 4).filter {
        ($0 / 4) % width >= column && ($0 / 4) % width < right
      }
      .map { bytes[$0 + 1] }.filter { $0 != 128 }
    }
    XCTAssertGreaterThan(try textInk().max() ?? 0, 200, "ダークでは白い字")
    opened.surface.placed.view.appearance = NSAppearance(named: .aqua)
    let light = try textInk()
    XCTAssertFalse(light.isEmpty)
    XCTAssertLessThan(light.max() ?? 255, 128, "ライトに変えると黒い字（灰色の地より暗い）")
  }

  func testDrawsInTheWindowsColorSpace() throws {
    let opened = try open("let a = 1\n")
    let surface = opened.surface
    let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
    XCTAssertEqual(surface.drawn.space, srgb, "窓に無ければ sRGB")
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.contentView = nil }
    window.colorSpace = .displayP3
    window.contentView = surface.placed.view
    XCTAssertEqual((surface.placed.view.layer as? CAMetalLayer)?.colorspace, p3)
    XCTAssertEqual(surface.drawn.space, p3)
    let keyword = try XCTUnwrap(surface.drawn.palette?.ink(.keyword)).color.packed
    let expected = try XCTUnwrap(
      NSColor(srgbRed: 0.34, green: 0.61, blue: 0.84, alpha: 1).usingColorSpace(.displayP3))
    XCTAssertEqual(
      [0, 8, 16].map { Int((keyword >> $0) & 0xFF) },
      [expected.redComponent, expected.greenComponent, expected.blueComponent].map {
        Int(($0 * 255).rounded())
      }, "字の色は窓の色空間の値")
    XCTAssertEqual(surface.snapshot()?.colorSpace, p3, "撮影の絵も窓の色空間")
    window.colorSpace = .sRGB
    surface.placed.view.viewDidChangeBackingProperties()
    XCTAssertEqual(surface.drawn.space, srgb, "窓の色空間が変われば解き直す")
  }

  func testClipsRightTellsWhetherTheTextContinuesToTheRight() throws {
    let narrow = try open("short\n", wraps: false)
    _ = narrow.surface.snapshot()
    XCTAssertFalse(narrow.surface.clipsRight, "短い行は続かない")
    let wide = try open(String(repeating: "x", count: 300) + "\n", wraps: false)
    _ = wide.surface.snapshot()
    XCTAssertTrue(wide.surface.clipsRight, "組んだ行で範囲が伸びれば続く")
    wide.surface.placed.scroll(ScrollInput(timestamp: 0, delta: SIMD2(-10_000, 0), precise: false))
    XCTAssertFalse(wide.surface.clipsRight, "右端まで送れば続かない")
  }

  func testReplaceAllKeepsTheHorizontalPositionUntilRemeasured() throws {
    let wide = String(repeating: "x", count: 300) + "\n"
    let opened = try open(wide, wraps: false)
    _ = opened.surface.snapshot()
    opened.surface.reveal(NSRange(location: 250, length: 0), policy: .minimal)
    _ = opened.surface.snapshot()
    pumpMain(until: { opened.surface.hiddenColumns > 0 })
    let hidden = opened.surface.hiddenColumns
    opened.surface.replaceAll(with: "y" + wide)
    XCTAssertEqual(opened.surface.hiddenColumns, hidden, "差し替えただけでは動かない")
    _ = opened.surface.snapshot()
    XCTAssertEqual(opened.surface.hiddenColumns, hidden, "測り直しても範囲の中なら保つ")
    opened.surface.replaceAll(with: "short\n")
    _ = opened.surface.snapshot()
    XCTAssertEqual(opened.surface.hiddenColumns, 0, "短くなれば新しい範囲に収める")
  }

  func testClosingReleasesTheContentOnTheRenderThread() throws {
    var opened: Opened? = try open("let a = 1\n")
    opened?.surface.flush()
    let id = try XCTUnwrap(opened?.surface.id)
    let material = try XCTUnwrap(opened?.surface.material)
    XCTAssertNotNil(material.read().content)
    let blocked = DispatchSemaphore(value: 0)
    RenderThread.shared.perform { _ in blocked.wait() }
    opened = nil
    XCTAssertNotNil(material.read().content, "main では手放さない")
    blocked.signal()
    let slot = RenderThread.shared.performAndWait { $0.slot(id) == nil }
    XCTAssertTrue(slot, "描画スレッドが面の持ち物を捨てる")
    XCTAssertNil(material.read().content)
  }

  private func shoot(_ opened: Opened) throws -> (bytes: [UInt8], width: Int) {
    let id = opened.surface.placed.id
    let gray = MTLClearColor(red: 128.0 / 255, green: 128.0 / 255, blue: 128.0 / 255, alpha: 1)
    opened.surface.flush()
    let image = try XCTUnwrap(
      RenderThread.shared.performAndWait {
        Transfer(value: $0.snapshot(id, at: CACurrentMediaTime(), background: gray))
      }
      .value)
    return (GlyphPixelTests.pixels(image), image.width)
  }

}
