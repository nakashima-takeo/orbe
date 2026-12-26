import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorTypingPerfTests {
  func testMultiCursorKeystrokeMainTime() throws {
    let warm = try openEditor("warm\n")
    warm.document.surface.placeView.keyDown(with: .key("/", []))
    warm.window.orderOut(nil)
    for (expected, needle, medianLimit, p95Limit) in [
      (1000, "marker", 16.0, 20.0), (10_000, "offset", 160.0, 200.0),
    ] {
      try gateMultiCursor(
        expected: expected, needle: needle, medianLimit: medianLimit, p95Limit: p95Limit)
    }
  }

  private func gateMultiCursor(
    expected: Int, needle: String, medianLimit: Double, p95Limit: Double
  ) throws {
    let opened = try openEditor(Self.markedSource(bytes: 1_000_000, markers: 1000))
    defer { opened.window.orderOut(nil) }
    let document = opened.document
    let baseLength = document.text.length
    let baseLines = document.text.lineCount
    opened.pane.showSearch()
    opened.pane.search.setNeedle("offset")
    XCTAssertTrue(pumpUntilCaughtUp(document))
    pumpMain(until: { !opened.pane.search.matches.isEmpty }, "一致が届く")
    let matches = opened.pane.search.matches.count
    let surface = document.surface
    let view = try XCTUnwrap(surface.placeView as? MetalTextView)
    opened.window.makeFirstResponder(view)
    surface.selectedRange =
      (document.text.substring(NSRange(location: 0, length: baseLength)) as NSString)
      .range(of: needle)
    view.selectHighlights(nil)
    view.moveRight(nil)
    let cursors = surface.cursorSelections.count
    XCTAssertEqual(cursors, expected, "前提: カーソルの数")
    XCTAssertTrue(surface.cursorSelections.allSatisfy { $0.length == 0 }, "前提: 選択を畳んでから測る")
    let cpu = measureMultiCursorKeystrokes(
      opened, view: view, baseLength: baseLength, matches: matches)
    reportPerf(
      "1MB cursors \(cursors) find \(matches)", "multi-cursor keystroke-main", cpu, digits: 2)
    assertKeystrokeGate(cpu, medianLimit: medianLimit, p95Limit: p95Limit, "\(expected) 本: 打鍵 1 回")
    XCTAssertEqual(surface.cursorSelections.count, expected, "前提: カーソルの数")
    XCTAssertTrue(surface.cursorSelections.allSatisfy { $0.length == 0 }, "前提: 選択を畳んだまま改行を測る")
    document.baseline = document.text.substring(NSRange(location: 0, length: document.text.length))
    pumpMain(until: { document.hunksAreCurrent }, timeout: 60, "baseline との差が届く")
    let enter = measureMultiCursorEnters(
      opened, view: view, baseLines: baseLines, matches: matches)
    reportPerf(
      "1MB cursors \(cursors) find \(matches)", "multi-cursor enter-main (baseline あり)", enter,
      digits: 2)
    assertKeystrokeGate(
      enter, medianLimit: medianLimit, p95Limit: p95Limit, "\(expected) 本: git 管理下の Enter 1 回")
  }

  func testMultiCursorKeystrokeMainTimeOnWrappedLines() throws {
    let warm = try openEditor("warm\n")
    warm.document.surface.placeView.keyDown(with: .key("/", []))
    warm.window.orderOut(nil)
    for (expected, perLine, medianLimit, p95Limit) in [
      (1000, 1, 16.0, 20.0), (10_000, 10, 160.0, 200.0),
    ] {
      let words = "wrapped words flow on to the next segment of the line "
      let line = (0..<perLine).map { _ in words + "marker " }.joined()
      let filler = String(repeating: words, count: max(1, (400 - line.count) / words.count))
      let text = (0..<(expected / perLine)).map { "\($0) " + line + filler }.joined(separator: "\n")
      let opened = try openEditor(text, extension: "md")
      defer { opened.window.orderOut(nil) }
      let document = opened.document
      let baseLength = document.text.length
      XCTAssertTrue(pumpUntilCaughtUp(document))
      let surface = document.surface
      let view = try XCTUnwrap(surface.placeView as? MetalTextView)
      XCTAssertNotNil(try XCTUnwrap(surface as? MetalTextSurface).rows.wrapping, "前提: 本文は折り返す")
      opened.window.makeFirstResponder(view)
      surface.selectedRange = (text as NSString).range(of: "marker")
      view.selectHighlights(nil)
      view.moveRight(nil)
      let cursors = surface.cursorSelections.count
      XCTAssertEqual(cursors, expected, "前提: カーソルの数")
      XCTAssertTrue(surface.cursorSelections.allSatisfy { $0.length == 0 }, "前提: 選択を畳んでから測る")
      let cpu = measureMultiCursorKeystrokes(opened, view: view, baseLength: baseLength)
      reportPerf("wrapped cursors \(cursors)", "multi-cursor keystroke-main", cpu, digits: 2)
      assertKeystrokeGate(
        cpu, medianLimit: medianLimit, p95Limit: p95Limit, "\(expected) 本: 折り返した行の打鍵 1 回")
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

  private func measureKeys(
    _ keys: [String], on view: NSView, interval: TimeInterval
  ) -> [Double] {
    keys.map { key in
      let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
      view.keyDown(with: .key(key, []))
      let cpu = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6
      RunLoop.main.run(until: Date().addingTimeInterval(interval))
      return cpu
    }
  }

  private func measureMultiCursorKeystrokes(
    _ opened: OpenedEditor, view: MetalTextView, baseLength: Int, matches: Int? = nil
  ) -> [Double] {
    view.keyDown(with: .key("a", []))
    rewindMultiCursor(opened, view: view, baseLength: baseLength, matches: matches)
    let keys = Array("abcd ").map(String.init)
    var cpu: [Double] = []
    for _ in 0..<13 {
      cpu += measureKeys(keys, on: view, interval: 0.02)
      if let matches {
        XCTAssertEqual(opened.pane.search.matches.count, matches, "前提: 打鍵中も検索一致を維持する")
      }
      rewindMultiCursor(opened, view: view, baseLength: baseLength, matches: matches)
    }
    return cpu
  }

  private func rewindMultiCursor(
    _ opened: OpenedEditor, view: MetalTextView, baseLength: Int, matches: Int?
  ) {
    let document = opened.document
    while document.text.length > baseLength, view.undoManager?.canUndo == true {
      view.undo(nil)
    }
    XCTAssertEqual(document.text.length, baseLength)
    document.surface.markUndoBoundary()
    if let matches {
      if opened.pane.search.matches.count != matches {
        opened.pane.search.seed("")
        opened.pane.search.seed("offset")
        pumpMain(
          until: { opened.pane.search.matches.count == matches }, timeout: 60, "検索一致が復元される")
      } else {
        opened.pane.search.refreshDelay.cancel()
      }
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
  }

  private func measureMultiCursorEnters(
    _ opened: OpenedEditor, view: MetalTextView, baseLines: Int, matches: Int
  ) -> [Double] {
    let document = opened.document
    let reset = {
      while document.text.lineCount > baseLines, view.undoManager?.canUndo == true {
        view.undo(nil)
      }
      XCTAssertEqual(document.text.lineCount, baseLines)
      document.surface.markUndoBoundary()
      if opened.pane.search.matches.count != matches {
        opened.pane.search.seed("")
        opened.pane.search.seed("offset")
      } else {
        opened.pane.search.refreshDelay.cancel()
      }
      pumpMain(
        until: { document.hunksAreCurrent && opened.pane.search.matches.count == matches },
        timeout: 60, "baseline との差と検索一致が揃う")
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    view.keyDown(with: .key("\r", []))
    reset()
    var enter: [Double] = []
    for _ in 0..<9 {
      enter += measureKeys(Array(repeating: "\r", count: 5), on: view, interval: 0.02)
      reset()
    }
    return enter
  }
}
