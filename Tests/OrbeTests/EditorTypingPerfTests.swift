import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

@MainActor
final class EditorTypingPerfTests: OrbeTestCase {
  override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["ORBE_EDITOR_PERF"] == "1", "ORBE_EDITOR_PERF=1 で走る")
  }

  func testTypingMainTimeAcrossSizes() throws {
    for (label, bytes) in [("64KB", 64_000), ("1MB", 1_000_000), ("8MB", 8_000_000)] {
      let text = Self.swiftSource(bytes: bytes)
      for tracked in [false, true] {
        let opened = try openEditor(text)
        if tracked {
          opened.document.baseline = text
          XCTAssertTrue(opened.document.waitUntilCaughtUp(timeout: 60))
        }
        let timer = EditTimer(inner: opened.document)
        opened.document.surface.delegate = timer
        type(into: opened)
        reportPerf(
          label, tracked ? "typing-main (baseline あり)" : "typing-main", timer.times, digits: 3)
        opened.document.surface.delegate = opened.document
        opened.window.orderOut(nil)
      }
    }
  }

  func testKeystrokeMainTime() throws {
    let warm = try openEditor("warm\n")
    warm.document.surface.placeView.keyDown(with: .key("/", []))
    try compose(into: warm, count: 20)
    warm.window.orderOut(nil)
    let long = String(repeating: "x", count: 9_990) + "\n" + Self.swiftSource(bytes: 20_000)
    for (label, text) in [
      ("200KB", Self.swiftSource(bytes: 200_000)), ("1MB", Self.swiftSource(bytes: 1_000_000)),
      ("long-line", long),
    ] {
      let opened = try openEditor(text)
      let row = label == "long-line" ? 0 : opened.document.text.lineCount / 3
      let caret = label == "long-line" ? 9_990 : opened.document.text.lineStart(row + 5) + 4
      try gateKeystrokes(opened, baseline: text, label: label, caret: caret)
    }
  }

  func testKeystrokeMainTimeInJapanese() throws {
    let warm = try openEditor("warm\n")
    warm.document.surface.placeView.keyDown(with: .key("/", []))
    try compose(into: warm, count: 20)
    warm.window.orderOut(nil)
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    for (label, path, needle) in [
      ("japanese-markdown", "docs/spec/editor/faces.md", "。"),
      ("symbols-after-japanese", "docs/spec/palette/worktree.md", "▪ タブ中"),
      ("long-japanese-paragraph", "docs/spec/editor/code.md", "を丸ごと置き換える"),
    ] {
      let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
      let opened = try openEditor(text, extension: "md")
      let units = opened.document.text
      let from = needle == "。" ? units.lineStart(units.lineCount / 3) : 0
      let found = (text as NSString).range(
        of: needle, range: NSRange(location: from, length: (text as NSString).length - from))
      XCTAssertNotEqual(found.location, NSNotFound, "\(label): 前提: 打つ所がある")
      try gateKeystrokes(opened, baseline: text, label: label, caret: found.location)
    }
  }

  private func gateKeystrokes(
    _ opened: OpenedEditor, baseline: String, label: String, caret: Int
  ) throws {
    opened.document.baseline = baseline
    XCTAssertTrue(opened.document.waitUntilCaughtUp(timeout: 60))
    opened.document.surface.selectedRange = NSRange(location: caret, length: 0)
    opened.document.surface.reveal(NSRange(location: caret, length: 0), policy: .center)
    let surface = try XCTUnwrap(opened.document.surface as? MetalTextSurface)
    XCTAssertNotNil(surface.snapshot(), "\(label): 前提: 打鍵の前に見えている行を描ける")
    var cpu: [Double] = []
    var wall: [Double] = []
    for character in String(repeating: "let value = compute(offset) ok ", count: 3) {
      let began = (clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID), CACurrentMediaTime())
      opened.document.surface.placeView.keyDown(with: .key(String(character), []))
      cpu.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began.0) / 1e6)
      wall.append((CACurrentMediaTime() - began.1) * 1000)
      RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    reportPerf(label, "keystroke-main (baseline あり)", cpu, digits: 3)
    reportPerf(label, "keystroke-main-wall (参考)", wall, digits: 3)
    let sorted = cpu.sorted()
    XCTAssertLessThanOrEqual(
      sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.99))], 1,
      "\(label): 打鍵 1 回の main のスレッドの CPU 時間の p99")
    XCTAssertNotNil(surface.snapshot(), "\(label): 前提: 変換の前に見えている行を描ける")
    let composing = try compose(into: opened)
    reportPerf(
      label, "composition-main 続き (baseline あり)", composing.continuing.cpu, digits: 3)
    reportPerf(
      label, "composition-main 始まり (baseline あり)", composing.starting.cpu, digits: 3)
    reportPerf(
      label, "composition-main-wall 続き (参考)", composing.continuing.wall, digits: 3)
    reportPerf(
      label, "composition-main-wall 始まり (参考)", composing.starting.wall, digits: 3)
    XCTAssertLessThanOrEqual(
      Self.p99(composing.continuing.cpu), 1,
      "\(label): 変換の続きの呼び出し 1 回（読み返し込み）の main のスレッドの CPU 時間の p99")
    XCTAssertLessThanOrEqual(
      Self.p99(composing.starting.cpu), 1,
      "\(label): 変換の始まりの呼び出し 1 回（読み返し込み）の main のスレッドの CPU 時間の p99")
    opened.window.orderOut(nil)
  }

  func testMultiCursorKeystrokeMainTime() throws {
    let warm = try openEditor("warm\n")
    warm.document.surface.placeView.keyDown(with: .key("/", []))
    warm.window.orderOut(nil)
    for (expected, needle, limit) in [(1000, "marker", 16.0), (10_000, "offset", 160.0)] {
      let opened = try openEditor(Self.markedSource(bytes: 1_000_000, markers: 1000))
      let document = opened.document
      opened.pane.showSearch()
      opened.pane.search.setNeedle("offset")
      XCTAssertTrue(pumpUntilCaughtUp(document))
      pumpMain(until: { !opened.pane.search.matches.isEmpty }, "一致が届く")
      let matches = opened.pane.search.matches.count
      let surface = document.surface
      opened.window.makeFirstResponder(surface.placeView)
      let first =
        (document.text.substring(NSRange(location: 0, length: document.text.length))
        as NSString).range(of: needle)
      surface.selectedRange = first
      surface.placeView.perform(NSSelectorFromString("selectHighlights:"), with: nil)
      let cursors = surface.cursorSelections.count
      func type(_ keys: [String]) -> [Double] {
        keys.map { key in
          let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
          surface.placeView.keyDown(with: .key(key, []))
          let cpu = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6
          RunLoop.main.run(until: Date().addingTimeInterval(0.1))
          return cpu
        }
      }
      func p95(_ cpu: [Double]) -> Double {
        let sorted = cpu.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
      }
      let cpu = type(String(repeating: "abc ", count: 8).map(String.init))
      reportPerf(
        "1MB cursors \(cursors) find \(matches)", "multi-cursor keystroke-main", cpu, digits: 2)
      XCTAssertEqual(cursors, expected, "前提: カーソルの数")
      XCTAssertLessThanOrEqual(
        p95(cpu), limit, "\(expected) 本: 打鍵 1 回の main のスレッドの CPU 時間の p95")

      document.baseline = document.text.substring(
        NSRange(location: 0, length: document.text.length))
      pumpMain(until: { document.hunksAreCurrent }, "baseline との差が届く")
      let enter = type(Array(repeating: "\r", count: 8))
      reportPerf(
        "1MB cursors \(cursors) find \(matches)", "multi-cursor enter-main (baseline あり)", enter,
        digits: 2)
      XCTAssertLessThanOrEqual(
        p95(enter), limit, "\(expected) 本: git 管理下の Enter 1 回の main のスレッドの CPU 時間の p95")
      opened.window.orderOut(nil)
    }
  }

  func testMultiCursorKeystrokeMainTimeOnWrappedLines() throws {
    let warm = try openEditor("warm\n")
    warm.document.surface.placeView.keyDown(with: .key("/", []))
    warm.window.orderOut(nil)
    for (expected, perLine, limit) in [(1000, 1, 16.0), (10_000, 10, 160.0)] {
      let words = "wrapped words flow on to the next segment of the line "
      let line = (0..<perLine).map { _ in words + "marker " }.joined()
      let filler = String(repeating: words, count: max(1, (400 - line.count) / words.count))
      let text = (0..<(expected / perLine)).map { "\($0) " + line + filler }.joined(separator: "\n")
      let opened = try openEditor(text, extension: "md")
      let document = opened.document
      XCTAssertTrue(pumpUntilCaughtUp(document))
      let surface = document.surface
      XCTAssertNotNil(try XCTUnwrap(surface as? MetalTextSurface).rows.wrapping, "前提: 本文は折り返す")
      opened.window.makeFirstResponder(surface.placeView)
      surface.selectedRange = (text as NSString).range(of: "marker")
      surface.placeView.perform(NSSelectorFromString("selectHighlights:"), with: nil)
      let cursors = surface.cursorSelections.count
      var cpu: [Double] = []
      for key in String(repeating: "abc ", count: 8).map(String.init) {
        let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        surface.placeView.keyDown(with: .key(key, []))
        cpu.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
      }
      reportPerf("wrapped cursors \(cursors)", "multi-cursor keystroke-main", cpu, digits: 2)
      XCTAssertEqual(cursors, expected, "前提: カーソルの数")
      let sorted = cpu.sorted()
      XCTAssertLessThanOrEqual(
        sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))], limit,
        "\(expected) 本: 折り返した行の打鍵 1 回の main のスレッドの CPU 時間の p95")
      opened.window.orderOut(nil)
    }
  }

  static func markedSource(bytes: Int, markers: Int) -> String {
    let lines = swiftSource(bytes: bytes).components(separatedBy: "\n")
    let comments = lines.indices.filter { lines[$0].hasSuffix("// counter") }
    let step = max(1, comments.count / markers)
    var marked = lines
    for index in stride(from: 0, to: comments.count, by: step).prefix(markers) {
      let row = comments[index]
      marked[row] = marked[row].replacingOccurrences(of: "// counter", with: "// marker")
    }
    return marked.joined(separator: "\n")
  }

  private struct MainTimes {
    var cpu: [Double] = []
    var wall: [Double] = []
  }

  @discardableResult
  private func compose(into opened: OpenedEditor, count: Int = 60) throws -> (
    starting: MainTimes, continuing: MainTimes
  ) {
    let client = try XCTUnwrap(opened.document.surface.placeView as? NSTextInputClient)
    let whole = NSRange(location: NSNotFound, length: 0)
    var starting = MainTimes()
    var continuing = MainTimes()
    for k in 0..<count {
      let length = k % 20 + 1
      let reading = String(repeating: "か", count: length)
      let began = (clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID), CACurrentMediaTime())
      if length == 20 {
        client.insertText(reading, replacementRange: whole)
      } else {
        client.setMarkedText(
          reading, selectedRange: NSRange(location: length / 2, length: (length + 1) / 2),
          replacementRange: whole)
      }
      let marked = client.markedRange()
      if marked.location != NSNotFound {
        let rect = client.firstRect(forCharacterRange: marked, actualRange: nil)
        _ = client.firstRect(forCharacterRange: client.selectedRange(), actualRange: nil)
        _ = client.characterIndex(for: NSPoint(x: rect.midX, y: rect.midY))
      }
      let cpu = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began.0) / 1e6
      let wall = (CACurrentMediaTime() - began.1) * 1000
      if length == 1 {
        starting.cpu.append(cpu)
        starting.wall.append(wall)
      } else {
        continuing.cpu.append(cpu)
        continuing.wall.append(wall)
      }
      RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    return (starting, continuing)
  }

  private static func p99(_ times: [Double]) -> Double {
    let sorted = times.sorted()
    return sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.99))]
  }

  private func type(into opened: OpenedEditor) {
    let document = opened.document
    let caret = document.text.lineStart(document.text.lineCount / 3 + 5) + 4
    document.surface.selectedRange = NSRange(location: caret, length: 0)
    document.surface.reveal(NSRange(location: caret, length: 0), policy: .center)
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    for character in "let value = compute(offset) ok" {
      document.surface.placeView.keyDown(with: .key(String(character), []))
      RunLoop.main.run(until: Date().addingTimeInterval(0.005))
    }
  }

  static func swiftSource(bytes: Int) -> String {
    let unit = """
      struct Item {
        let name: String
        var offset: Int = 0  // counter
        func render(into buffer: inout [String]) {
          buffer.append("\\(name): \\(offset)")
        }
      }

      """
    var text = ""
    var k = 0
    while text.utf8.count < bytes {
      k += 1
      text += unit.replacingOccurrences(of: "Item", with: "Item\(k)")
    }
    return text
  }
}

@MainActor
final class EditTimer: TextSurfaceDelegate {
  let inner: EditorDocument
  private(set) var times: [Double] = []

  init(inner: EditorDocument) { self.inner = inner }

  func surface(_ surface: any TextSurface, didChange edits: [TextEdit]) {
    let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    inner.surface(surface, didChange: edits)
    times.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6)
  }
  func surface(_ surface: any TextSurface, focusDidChange focused: Bool) {
    inner.surface(surface, focusDidChange: focused)
  }
  func surfaceDidChangeViewport(_ surface: any TextSurface) {
    inner.surfaceDidChangeViewport(surface)
  }
  func surfaceDidChangeSelection(_ surface: any TextSurface) {
    inner.surfaceDidChangeSelection(surface)
  }
  func surfaceContent(_ surface: any TextSurface) -> SurfaceContent {
    inner.surfaceContent(surface)
  }
}
