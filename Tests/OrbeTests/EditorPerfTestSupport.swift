import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorCore

struct OpenedEditor {
  let tab: WorkspaceTab
  let pane: EditorPaneView
  let window: NSWindow
  let document: EditorDocument
}

struct EditorWindow {
  let tab: WorkspaceTab
  let pane: EditorPaneView
  let window: NSWindow
}

extension OrbeTestCase {
  @MainActor
  func openEditor(_ text: String, extension ext: String = "swift") throws -> OpenedEditor {
    let host = try editorWindow()
    let url = try caseFile("big-\(UUID().uuidString).\(ext)", text)
    let document = try host.tab.group.editor.open(url, as: .pinned)
    host.pane.layoutSubtreeIfNeeded()
    pumpMain(until: { document.surface.viewport.visibleLines > 0 }, "面が大きさを持つ")
    XCTAssertTrue(document.waitUntilCaughtUp(timeout: 60))
    host.window.makeFirstResponder(document.surface.placeView)
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    return OpenedEditor(tab: host.tab, pane: host.pane, window: host.window, document: document)
  }

  @MainActor
  func editorWindow() throws -> EditorWindow {
    let queries = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let tab = WorkspaceTab.alone(
      cwd: TestScratch.caseDir.path,
      editorSurfaces: EditorSurfaces(queriesRoot: queries))
    let window = mountEditor(tab, width: 1200, height: 800)
    window.appearance = NSAppearance(named: .darkAqua)
    return EditorWindow(tab: tab, pane: tab.group.view.editor, window: window)
  }

  @MainActor
  func pumpUntilCaughtUp(_ document: EditorDocument, timeout: TimeInterval = 60) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !document.isCaughtUp, Date() < deadline {
      RunLoop.main.run(until: Date().addingTimeInterval(0.001))
    }
    return document.isCaughtUp
  }

  @MainActor
  func runShownWindow(for seconds: TimeInterval) {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      let event = NSApp.nextEvent(
        matching: .any, until: deadline, inMode: .default,
        dequeue: true)
      if let event { NSApp.sendEvent(event) }
    }
  }

  @MainActor
  func mainTime(_ body: () throws -> Void) rethrows -> (cpu: Double, wall: Double) {
    let began = (clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID), CACurrentMediaTime())
    try body()
    return (
      Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began.0) / 1e6,
      (CACurrentMediaTime() - began.1) * 1000
    )
  }

  func perfMedian(_ times: [Double]) -> Double {
    let sorted = times.sorted()
    return sorted[sorted.count / 2]
  }

  func perfP95(_ times: [Double]) -> Double {
    let sorted = times.sorted()
    return sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
  }

  func reportPerf(_ label: String, _ name: String, _ times: [Double], digits: Int = 1) {
    let median = perfMedian(times)
    let p95 = perfP95(times)
    let format = "%.\(digits)f"
    print(
      "PERF", label, name, "median", String(format: format, median), "p95",
      String(format: format, p95), "max", String(format: format, times.max() ?? 0))
  }
}

extension EditorDocument {
  var visibleRange: NSRange {
    let viewport = surface.viewport
    let first = viewport.top.line
    let start = text.lineStart(first)
    return NSRange(
      location: start, length: text.lineEnd(first + Int(viewport.visibleLines.rounded(.up))) - start
    )
  }

  func visibleRoleChanges(
    after typed: () -> Void, since start: UInt64, timeout: TimeInterval = 60
  ) -> [(time: Double, roles: [HighlightSpan])] {
    typed()
    var last = roles.roles(in: visibleRange)
    var changes: [(time: Double, roles: [HighlightSpan])] = []
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
      RunLoop.main.run(until: Date().addingTimeInterval(0.001))
      let now = roles.roles(in: visibleRange)
      if now != last {
        changes.append((Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000, now))
        last = now
      }
    } while !isCaughtUp && Date() < deadline
    return changes
  }
}
