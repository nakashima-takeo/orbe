import AppKit
import XCTest

@testable import Orbe
@testable import OrbeEditorCore

@MainActor
final class EditorSyntaxPerfTests: OrbeTestCase {
  override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["ORBE_EDITOR_PERF"] == "1", "ORBE_EDITOR_PERF=1 で走る")
  }

  func testCrumblingKeystroke() throws {
    for (label, ext, text) in [
      ("1MB", "swift", EditorTypingPerfTests.swiftSource(bytes: 1_000_000)),
      ("1MB-js", "js", Self.taggedTemplateSource(bytes: 1_000_000)),
    ] {
      let opened = try openEditor(text, extension: ext)
      let document = opened.document
      let middle = document.text.lineCount / 2
      let caret = NSRange(location: document.text.lineStart(middle), length: 0)
      document.surface.selectedRange = caret
      document.surface.reveal(caret, policy: .center)
      for character in "let v = f" {
        document.surface.placeView.keyDown(with: .key(String(character), []))
      }
      XCTAssertTrue(document.waitUntilCaughtUp(timeout: 60))
      let parse = try incrementalParse(of: document, inserting: "(")
      RunLoop.main.run(until: Date().addingTimeInterval(0.5))

      let began = CPUClock()
      let start = DispatchTime.now().uptimeNanoseconds
      let changes = document.visibleRoleChanges(
        after: { document.surface.placeView.keyDown(with: .key("(", [])) }, since: start)
      XCTAssertTrue(document.isCaughtUp)
      let complete = began.elapsed
      let cpu = began.backgroundCPU
      let final = document.roles.roles(in: document.visibleRange)
      let settled =
        changes.first { change in
          changes.drop { $0.time < change.time }.allSatisfy { $0.roles == final }
        }?.time ?? 0
      print(
        "PERF", label, "crumbling-keystroke background-cpu", ms(cpu), "visible-final",
        ms(settled), "complete", ms(complete), "visible-changes", changes.count,
        "incremental-parse", ms(parse))

      let parsed = document.syntax?.parseCount ?? 0
      let burst = CPUClock()
      for index in 0..<50 {
        document.surface.placeView.keyDown(with: .key(index % 2 == 0 ? "a" : "b", []))
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
      }
      let typing = burst.backgroundCPU
      let stopped = burst.elapsed
      XCTAssertTrue(pumpUntilCaughtUp(document))
      print(
        "PERF", label, "crumbled-burst(50x30ms) background-cpu typing", ms(typing), "after",
        ms(burst.backgroundCPU - typing), "parses", (document.syntax?.parseCount ?? 0) - parsed,
        "last-key-to-complete", ms(burst.elapsed - stopped))
      opened.window.orderOut(nil)
    }
  }

  func testOpeningUntilComplete() throws {
    for (label, ext, text) in [
      ("1MB", "swift", EditorTypingPerfTests.swiftSource(bytes: 1_000_000)),
      ("1MB-js", "js", Self.taggedTemplateSource(bytes: 1_000_000)),
      ("1MB-md", "md", Self.markdownSource(bytes: 1_000_000)),
    ] {
      let times = try (0..<3).map { _ -> Double in
        let host = try editorWindow()
        let url = try caseFile("big-\(UUID().uuidString).\(ext)", text)
        let clock = CPUClock()
        let document = try host.tab.group.editor.open(url, as: .pinned)
        host.pane.layoutSubtreeIfNeeded()
        XCTAssertTrue(pumpUntilCaughtUp(document))
        let elapsed = clock.elapsed
        host.window.orderOut(nil)
        return elapsed
      }
      reportPerf(label, "open-until-complete", times)
    }
  }

  private func ms(_ value: Double) -> String { String(format: "%.1f", value) }

  private func incrementalParse(of document: EditorDocument, inserting insertion: String) throws
    -> Double
  {
    let text = document.text
    let at = document.surface.selectedRange.location
    let registry = LanguageRegistry(
      queriesRoot: Bundle(for: Self.self).bundleURL.deletingLastPathComponent())
    let layers = SyntaxLayers(
      rules: try XCTUnwrap(registry.rules(for: try XCTUnwrap(document.language))),
      registry: registry,
      cancellation: SyntaxCancellation())
    layers.parseAll(text)
    var edited = text
    edited.replace(NSRange(location: at, length: 0), with: insertion)
    let start = text.point(at: at)
    var log = EditLog()
    let record = log.append(
      TextEdit(range: NSRange(location: at, length: 0), replacement: insertion),
      at: EditSpan(
        start: start, oldEnd: start,
        newEnd: TextPoint(row: start.row, column: start.column + insertion.utf16.count)))
    let started = DispatchTime.now().uptimeNanoseconds
    _ = layers.apply([record], text: edited)
    return Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
  }

  static func markdownSource(bytes: Int) -> String {
    let unit = """
      # Section

      Some *emphasis* and `code` with a [link](https://example.com) here.
      > quoted **strong** text

      ```js
      const value = compute(1); // note
      ```

      - item one
      - item `two`


      """
    var text = ""
    while text.utf8.count < bytes { text += unit }
    return text
  }

  static func taggedTemplateSource(bytes: Int) -> String {
    let unit = """
      const view = html`<div class="item">${name}</div>`;
      const style = css`.item { color: red; }`;
      function render(items) {
        return items.map((item) => item.name + 1); // note
      }

      """
    var text = ""
    var k = 0
    while text.utf8.count < bytes {
      k += 1
      text += unit.replacingOccurrences(of: "view", with: "view\(k)")
        .replacingOccurrences(of: "render", with: "render\(k)")
    }
    return text
  }
}

@MainActor
private struct CPUClock {
  private let start = DispatchTime.now().uptimeNanoseconds
  private let process = CPUClock.processCPU()
  private let main = CPUClock.mainCPU()

  var elapsed: Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000 }
  var backgroundCPU: Double {
    (Self.processCPU() - process) - (Self.mainCPU() - main)
  }

  private static func processCPU() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return milliseconds(usage.ru_utime) + milliseconds(usage.ru_stime)
  }

  private static func mainCPU() -> Double {
    var info = thread_basic_info()
    var count = mach_msg_type_number_t(
      MemoryLayout<thread_basic_info>.size / MemoryLayout<natural_t>.size)
    let thread = mach_thread_self()
    defer { mach_port_deallocate(mach_task_self_, thread) }
    _ = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
      }
    }
    return Double(info.user_time.seconds + info.system_time.seconds) * 1000
      + Double(info.user_time.microseconds + info.system_time.microseconds) / 1000
  }

  private static func milliseconds(_ time: timeval) -> Double {
    Double(time.tv_sec) * 1000 + Double(time.tv_usec) / 1000
  }
}
