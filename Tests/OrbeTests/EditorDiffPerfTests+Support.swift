import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffPerfTests {
  struct Strokes {
    let place: (EditorDocument) -> NSRange
    var cursors = 1
    let keys: [String]
    var pause = 0.01
    var check: (EditorDiff) throws -> Void = { _ in }
    var lineChange: Int?
  }

  static let typingKeys =
    Array("let value = compute(offset) ok").map(String.init) + ["\r", "x", "\r"]

  static func caret(in document: EditorDocument, target: Target) -> NSRange {
    let text = document.text
    var row = text.lineCount / 3 + 1
    let changed = { (row: Int) in document.hunks.contains { $0.newLines.contains(row) } }
    let blank = { (row: Int) in text.contentRange(ofRow: row).length == 0 }
    while changed(row) != (target == .changed) || blank(row) { row += 1 }
    let caret =
      text.lineStart(row) + (target == .changed ? text.contentRange(ofRow: row).length / 2 : 4)
    return NSRange(location: caret, length: 0)
  }

  func typeInWorkingTreeDiff(
    _ repo: TempGitRepo, file: String, mode: EditorDiff.Mode, _ strokes: Strokes, _ name: String
  ) throws -> [Double] {
    let (tab, window) = diffWindow(repo, width: mode == .side ? 1400 : 1200)
    defer {
      tab.group.editor.closeDiff(on: .changes)
      window.orderOut(nil)
      window.contentView = nil
    }
    let diff = try tab.group.editor.openDiff(
      EditorDiff.Key(root: repo.root, path: file, kind: .workingTree))
    settle(diff, name)
    let document = try XCTUnwrap(diff.document)
    XCTAssertTrue(pumpUntilCaughtUp(document))
    try strokes.check(diff)
    let surface = document.surface
    window.makeFirstResponder(surface.placeView)
    let range = strokes.place(document)
    surface.selectedRange = range
    if strokes.cursors > 1 {
      surface.placeView.perform(NSSelectorFromString("selectHighlights:"), with: nil)
    }
    XCTAssertEqual(surface.cursorSelections.count, strokes.cursors, "\(name): 前提: カーソルの数")
    surface.reveal(NSRange(location: range.location, length: 0), policy: .center)
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    let lines = document.text.lineCount
    var cpu: [Double] = []
    for key in strokes.keys {
      let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
      surface.placeView.keyDown(with: .key(key, []))
      cpu.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6)
      RunLoop.main.run(until: Date().addingTimeInterval(strokes.pause))
    }
    if let change = strokes.lineChange {
      XCTAssertEqual(document.text.lineCount - lines, change, "\(name): 前提: 行の数の増え")
    }
    XCTAssertTrue(pumpUntilCaughtUp(document))
    return cpu
  }

  func reportKeystrokes(_ name: String, _ cpu: [Double], gated: Bool) {
    let steady = Array(cpu.dropFirst())
    print("PERF", name, "diff first-keystroke-main (参考)", String(format: "%.3f", cpu[0]))
    reportPerf(name, "diff keystroke-main", steady, digits: 3)
    guard gated else { return }
    let sorted = steady.sorted()
    XCTAssertLessThanOrEqual(
      sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.99))], 1,
      "\(name): 打鍵 1 回の main のスレッドの CPU 時間の p99")
  }

  func diffWindow(_ repo: TempGitRepo, width: CGFloat) -> (tab: WorkspaceTab, window: NSWindow) {
    let queries = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let tab = WorkspaceTab.alone(
      cwd: repo.root, editorSurfaces: EditorSurfaces(queriesRoot: queries, language: { .ja }))
    let window = mountEditor(tab, width: width, height: 800)
    tab.group.view.editor.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    return (tab, window)
  }

  func settle(_ diff: EditorDiff, _ name: String) {
    pumpMain(
      until: {
        diff.content == .ready && diff.placement == .placed
          && (diff.presented != .side || diff.oldSurface != nil)
      }, timeout: 60, "\(name): 並びが出る")
    for surface in [diff.oldSurface, diff.newSurface] { (surface as? MetalTextSurface)?.flush() }
  }

  func mainTime(_ body: () throws -> Void) rethrows -> (cpu: Double, wall: Double) {
    let began = (clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID), CACurrentMediaTime())
    try body()
    return (
      Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began.0) / 1e6,
      (CACurrentMediaTime() - began.1) * 1000
    )
  }

  func reportTimes(_ name: String, _ times: [(cpu: Double, wall: Double)]) {
    let format = { (values: [Double]) in values.map { String(format: "%.1f", $0) } }
    let cpu = times.map(\.cpu)
    print(
      "PERF diff", name, "main CPU ms", format(cpu), "median",
      String(format: "%.1f", cpu.sorted()[cpu.count / 2]), "/ wall ms (参考)",
      format(times.map(\.wall)))
  }

  static func segments(of text: TextRope, rows: Range<Int>, on surface: MetalTextSurface) -> [Int] {
    guard let width = surface.wrapWidth(lineCount: text.lineCount) else { return [] }
    let metrics = surface.wrapMetrics(width: width, tabWidth: surface.wrapTabWidth)
    return LineWrap.wrap(rows: rows, in: text, metrics).map { $0?.segments ?? 1 }
  }

  static func contextCaret(in document: EditorDocument, from: Int) -> NSRange {
    let text = document.text
    var row = from
    while document.hunks.contains(where: {
      ($0.newLines.lowerBound - 1)...$0.newLines.upperBound ~= row
    }) || text.contentRange(ofRow: row).length < 5 {
      row += 1
    }
    return NSRange(location: text.lineStart(row) + 4, length: 0)
  }
}

@MainActor
final class ListPerfSource: EditorDiffSource {
  var onChange: ((EditorDiff.SourceChange) -> Void)?
  private let texts: EditorDiff.SideTexts

  static let sample: EditorDiff.SideTexts = {
    let lines = (0..<60).map { "let value\($0) = compute(\($0))" }
    var changed = lines
    changed[30] = "let value30 = compute(30) + 1"
    return EditorDiff.SideTexts(
      old: lines.joined(separator: "\n") + "\n", new: changed.joined(separator: "\n") + "\n")
  }()

  init(_ texts: EditorDiff.SideTexts = ListPerfSource.sample) {
    self.texts = texts
  }

  func resolve() -> EditorDiff.Resolution { .revisions(texts) }

  var isCaughtUp: Bool { true }
}
