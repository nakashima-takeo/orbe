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

  private static let compositionCharacters = Array(
    "あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわを")

  func testKeystrokeMainTime() throws {
    try warmUpEditor()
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
    try warmUpEditor()
    struct Scene {
      let label: String
      let text: String
      let needle: String
    }
    let paragraph = String(
      repeating: "日本語の文章と識別子（EditorDocument）を混ぜた長い段落で、折り返しと入力の負荷を測ります。",
      count: 60)
    let scenes = [
      Scene(
        label: "japanese-markdown",
        text: String(repeating: "# 見出し\n\n日本語の段落が続きます。次の文も続きます。\n\n", count: 40),
        needle: "。"
      ),
      Scene(
        label: "symbols-after-japanese",
        text: String(repeating: "- 項目の一覧 ◌ 作業中 ▪ 入力待ち → 遷移\n", count: 80),
        needle: "▪ 入力待ち"
      ),
      Scene(
        label: "long-japanese-paragraph",
        text: paragraph + "\n",
        needle: "折り返しと入力"
      ),
    ]
    for scene in scenes {
      let opened = try openEditor(scene.text, extension: "md")
      let units = opened.document.text
      let from = scene.needle == "。" ? units.lineStart(units.lineCount / 3) : 0
      let found = (scene.text as NSString).range(
        of: scene.needle,
        range: NSRange(location: from, length: (scene.text as NSString).length - from))
      XCTAssertNotEqual(found.location, NSNotFound, "\(scene.label): 前提: 打つ所がある")
      try gateKeystrokes(opened, baseline: scene.text, label: scene.label, caret: found.location)
    }
  }

  private func gateKeystrokes(
    _ opened: OpenedEditor, baseline: String, label: String, caret: Int
  ) throws {
    let document = opened.document
    document.baseline = baseline
    XCTAssertTrue(document.waitUntilCaughtUp(timeout: 60))
    let baseLength = document.text.length
    document.surface.selectedRange = NSRange(location: caret, length: 0)
    document.surface.reveal(NSRange(location: caret, length: 0), policy: .center)
    let surface = try XCTUnwrap(document.surface as? MetalTextSurface)
    let view = try XCTUnwrap(surface.placeView as? MetalTextView)
    XCTAssertNotNil(surface.snapshot(), "\(label): 前提: 打鍵の前に見えている行を描ける")
    view.keyDown(with: .key("x", []))
    rewind(document, surface: surface, view: view, toLength: baseLength, caret: caret)
    var keystrokes = MainTimes()
    for character in String(repeating: "let value = compute(offset) ok ", count: 5) {
      keystrokes.append(mainTime { view.keyDown(with: .key(String(character), [])) })
      RunLoop.main.run(until: Date().addingTimeInterval(0.005))
    }
    reportPerf(label, "keystroke-main (baseline あり)", keystrokes.cpu, digits: 3)
    reportPerf(label, "keystroke-main-wall (参考)", keystrokes.wall, digits: 3)
    assertKeystrokeGate(keystrokes.cpu, medianLimit: 1.0, p95Limit: 1.5, "\(label): 打鍵 1 回")
    rewind(document, surface: surface, view: view, toLength: baseLength, caret: caret)
    XCTAssertNotNil(surface.snapshot(), "\(label): 前提: 変換の前に見えている行を描ける")
    try warmUpComposition(in: opened)
    gateComposition(try compose(into: opened, cycles: 65), label: label)
    opened.window.orderOut(nil)
  }

  private struct MainTimes {
    var cpu: [Double] = []
    var wall: [Double] = []

    mutating func append(_ sample: (cpu: Double, wall: Double)) {
      cpu.append(sample.cpu)
      wall.append(sample.wall)
    }
  }

  private struct CompositionTimes {
    var starting = MainTimes()
    var continuing = MainTimes()
    var committing = MainTimes()
  }

  private struct CompositionSeries {
    let times: MainTimes
    let name: String
    let subject: String
  }

  private func gateComposition(_ times: CompositionTimes, label: String) {
    let series = [
      CompositionSeries(
        times: times.continuing, name: "続き", subject: "続きの呼び出し 1 回（読み返し込み）"),
      CompositionSeries(
        times: times.starting, name: "始まり", subject: "始まりの呼び出し 1 回（読み返し込み）"),
      CompositionSeries(times: times.committing, name: "確定", subject: "確定の呼び出し 1 回"),
    ]
    for item in series {
      reportPerf(label, "composition-main \(item.name) (baseline あり)", item.times.cpu, digits: 3)
    }
    for item in series {
      reportPerf(label, "composition-main-wall \(item.name) (参考)", item.times.wall, digits: 3)
    }
    for item in series {
      assertKeystrokeGate(
        item.times.cpu, medianLimit: 1.0, p95Limit: 1.5, "\(label): 変換の\(item.subject)")
    }
  }

  private func rewind(
    _ document: EditorDocument, surface: MetalTextSurface, view: MetalTextView, toLength: Int,
    caret: Int
  ) {
    while document.text.length != toLength, view.undoManager?.canUndo == true {
      view.undo(nil)
    }
    XCTAssertEqual(document.text.length, toLength)
    surface.selectedRange = NSRange(location: caret, length: 0)
    surface.markUndoBoundary()
    XCTAssertTrue(document.waitUntilCaughtUp(timeout: 60))
    RunLoop.main.run(until: Date().addingTimeInterval(0.005))
  }

  private func warmUpEditor() throws {
    let warm = try openEditor("warm\n")
    warm.document.surface.placeView.keyDown(with: .key("/", []))
    let client = try XCTUnwrap(warm.document.surface.placeView as? NSTextInputClient)
    let whole = NSRange(location: NSNotFound, length: 0)
    let all = String(Self.compositionCharacters) + "ん"
    client.setMarkedText(
      all, selectedRange: NSRange(location: 0, length: all.utf16.count), replacementRange: whole)
    readBackComposition(from: client)
    client.insertText("", replacementRange: whole)
    try compose(into: warm, cycles: 1)
    warm.window.orderOut(nil)
  }

  private func warmUpComposition(in opened: OpenedEditor) throws {
    let surface = opened.document.surface
    let client = try XCTUnwrap(surface.placeView as? NSTextInputClient)
    let whole = NSRange(location: NSNotFound, length: 0)
    client.setMarkedText(
      "ん", selectedRange: NSRange(location: 0, length: 1), replacementRange: whole)
    client.insertText("", replacementRange: whole)
    surface.markUndoBoundary()
    XCTAssertTrue(opened.document.waitUntilCaughtUp(timeout: 60))
    RunLoop.main.run(until: Date().addingTimeInterval(0.003))
  }

  @discardableResult
  private func compose(into opened: OpenedEditor, cycles: Int = 65) throws -> CompositionTimes {
    let document = opened.document
    let surface = document.surface
    let view = try XCTUnwrap(surface.placeView as? MetalTextView)
    let client = try XCTUnwrap(surface.placeView as? NSTextInputClient)
    let baseLength = document.text.length
    let whole = NSRange(location: NSNotFound, length: 0)
    let characters = Self.compositionCharacters
    var times = CompositionTimes()
    for cycle in 0..<cycles {
      let character = characters[cycle % characters.count]
      let committed = String(repeating: character, count: 20)
      for length in [1, 3, 7, 11, 15, 19] {
        let reading = String(repeating: character, count: length)
        let sample = mainTime {
          client.setMarkedText(
            reading, selectedRange: NSRange(location: length / 2, length: (length + 1) / 2),
            replacementRange: whole)
          readBackComposition(from: client)
        }
        if length == 1 { times.starting.append(sample) } else { times.continuing.append(sample) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.003))
      }
      times.committing.append(mainTime { client.insertText(committed, replacementRange: whole) })
      if (cycle + 1).isMultiple(of: 4) {
        while document.text.length > baseLength, view.undoManager?.canUndo == true {
          view.undo(nil)
        }
        XCTAssertEqual(document.text.length, baseLength)
        surface.markUndoBoundary()
        XCTAssertTrue(document.waitUntilCaughtUp(timeout: 60))
      }
      RunLoop.main.run(until: Date().addingTimeInterval(0.003))
    }
    return times
  }

  private func readBackComposition(from client: NSTextInputClient) {
    let marked = client.markedRange()
    guard marked.location != NSNotFound else { return }
    let rect = client.firstRect(forCharacterRange: marked, actualRange: nil)
    _ = client.firstRect(forCharacterRange: client.selectedRange(), actualRange: nil)
    _ = client.characterIndex(for: NSPoint(x: rect.midX, y: rect.midY))
  }

  func assertKeystrokeGate(
    _ cpu: [Double], medianLimit: Double, p95Limit: Double, _ subject: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertLessThanOrEqual(
      perfMedian(cpu), medianLimit, "\(subject)の main のスレッドの CPU 時間の中央値",
      file: file, line: line)
    XCTAssertLessThanOrEqual(
      perfP95(cpu), p95Limit, "\(subject)の main のスレッドの CPU 時間の p95",
      file: file, line: line)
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
