import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class ProjectSearchArrowPerfTests: OrbeTestCase {
  private struct Hosted {
    let repo: TempGitRepo
    let tab: WorkspaceTab
    let window: NSWindow
    @MainActor var pane: EditorPaneView { tab.group.view.editor }
    @MainActor var search: ProjectSearch { pane.projectSearch }
  }

  private static let files = 30

  override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["ORBE_EDITOR_PERF"] == "1", "ORBE_EDITOR_PERF=1 で走る")
  }

  private func host() throws -> Hosted {
    let repo = try TempGitRepo(name: "orbe-arrow-perf")
    let body = EditorTypingPerfTests.swiftSource(bytes: 1_000_000)
    for index in 0..<Self.files {
      try repo.write(String(format: "f%02d.swift", index), "// needle\n" + body)
    }
    let queries = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let tab = WorkspaceTab.alone(
      cwd: repo.root, editorSurfaces: EditorSurfaces(queriesRoot: queries))
    let window = hostEditor(tab, width: 1200, height: 800)
    window.appearance = NSAppearance(named: .darkAqua)
    let hosted = Hosted(repo: repo, tab: tab, window: window)
    hosted.pane.showProjectSearch(seed: nil)
    hosted.search.setPattern("needle")
    hosted.search.search()
    pumpMain(until: { hosted.search.phase == .done }, timeout: 60, "検索が終わる")
    pumpMain(until: { hosted.pane.searchResults.window != nil }, "結果の列が出る")
    return hosted
  }

  private func countingOpens(_ search: ProjectSearch, _ body: (() -> Int) -> Void) -> [Double] {
    var times: [Double] = []
    let open = search.onOpen
    defer { search.onOpen = open }
    search.onOpen = { id, opening in
      let began = CACurrentMediaTime()
      open(id, opening)
      times.append((CACurrentMediaTime() - began) * 1000)
    }
    body { times.count }
    return times
  }

  private static let arrow = String(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)!)

  private func press(_ list: RowListView<SearchResultsSource>, isRepeat: Bool) -> Double {
    let down = NSEvent.key(Self.arrow, [], isRepeat: isRepeat)
    let began = CACurrentMediaTime()
    list.keyDown(with: down)
    RunLoop.main.run(mode: .default, before: Date())
    return (CACurrentMediaTime() - began) * 1000
  }

  private func idle(_ seconds: TimeInterval) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
  }

  private func hold(
    _ hosted: Hosted, repeats: Int, interval: TimeInterval, delay: TimeInterval = 0.5,
    while running: () -> Bool = { true }
  ) -> (quiet: [Double], opens: Int) {
    let list = hosted.pane.searchResults.list
    var quiet: [Double] = []
    let opens = countingOpens(hosted.search) { opened in
      let time = press(list, isRepeat: false)
      if opened() == 0 { quiet.append(time) }
      idle(delay)
      for _ in 0..<repeats where running() {
        let began = Date()
        let before = opened()
        let time = press(list, isRepeat: true)
        if opened() == before { quiet.append(time) }
        RunLoop.main.run(until: began.addingTimeInterval(interval))
      }
      list.keyUp(with: .keyRelease(Self.arrow))
      idle(0.3)
    }
    return (quiet, opens.count)
  }

  func testHoldingDownOpensTwiceAndMeasuresQuietKeys() throws {
    let hosted = try host()
    hosted.window.makeFirstResponder(hosted.pane.searchResults.list)
    for interval in [0.03, 0.09] {
      let label = "arrow-hold every \(Int(interval * 1000))ms"
      for round in 0..<3 {
        hosted.search.select(ProjectSearch.RowID(path: "f00.swift", match: nil))
        idle(0.2)
        let (quiet, opens) = hold(hosted, repeats: Int(2 / interval), interval: interval)
        reportPerf("1MB×\(Self.files)", "\(label) quiet keys (round \(round))", quiet, digits: 2)
        print("PERF", "1MB×\(Self.files)", "\(label) opens (round \(round))", opens)
        XCTAssertEqual(opens, 2, "押しっぱなしで開くのは押し始めと離した後の 2 回")
      }
    }
    let open = hosted.search.onOpen
    hosted.search.onOpen = { _, _ in }
    defer { hosted.search.onOpen = open }
    for document in hosted.tab.group.editor.documents { hosted.tab.group.editor.close(document) }
    hosted.search.select(ProjectSearch.RowID(path: "f00.swift", match: nil))
    idle(0.2)
    let reference = hold(hosted, repeats: 66, interval: 0.03).quiet
    reportPerf(
      "1MB×\(Self.files)", "arrow-hold keys without opening (reference)", reference, digits: 2)
  }

  func testMeasuresReplacingThePreviewAgainstAPlainOpen() throws {
    let hosted = try host()
    let editor = hosted.tab.group.editor
    let match = { (index: Int) in
      ProjectSearch.RowID(path: String(format: "f%02d.swift", index), match: 0)
    }
    let click = { (index: Int) -> Double in
      let began = CACurrentMediaTime()
      hosted.search.click(match(index))
      RunLoop.main.run(mode: .default, before: Date())
      return (CACurrentMediaTime() - began) * 1000
    }
    var plain: [Double] = []
    for index in 0..<10 {
      for document in editor.documents { editor.close(document) }
      idle(0.2)
      plain.append(click(index))
    }
    var replacing: [Double] = []
    for index in 10..<20 {
      idle(0.2)
      XCTAssertNotNil(editor.preview, "前提: 入れ替える仮の文書がある")
      replacing.append(click(index))
    }
    XCTAssertEqual(editor.documents.count, 1, "入れ替えで開いている文書は増えない")
    reportPerf("1MB", "open by click (no preview to replace)", plain, digits: 1)
    reportPerf("1MB", "open by click (replacing the preview)", replacing, digits: 1)
  }

  func testMeasuresQuietKeysWhileSearching() throws {
    let hosted = try host()
    hosted.window.makeFirstResponder(hosted.pane.searchResults.list)
    var quiet: [Double] = []
    for _ in 0..<5 {
      hosted.search.search()
      quiet +=
        hold(
          hosted, repeats: 66, interval: 0.03, delay: 0, while: { hosted.search.isSearching }
        ).quiet
      pumpMain(until: { !hosted.search.isSearching }, timeout: 60)
    }
    reportPerf("1MB×\(Self.files)", "arrow-hold quiet keys while searching", quiet, digits: 2)
  }
}
