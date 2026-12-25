import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class ProjectSearchTests: OrbeTestCase {
  struct Fixture {
    let repo: TempGitRepo
    let session: EditorSession
    let search: ProjectSearch
  }

  func fixture(runner: GitRunner = .shared) throws -> Fixture {
    let repo = try TempGitRepo(name: "orbe-search")
    let session = EditorSession(surfaces: EditorSurfaces(queriesRoot: nil), defaultScreen: .files)
    let search = ProjectSearch(root: repo.root, runner: runner)
    search.documents = { [weak session] in session?.documents ?? [] }
    return Fixture(repo: repo, session: session, search: search)
  }

  func gate(_ fixture: Fixture) throws -> GrepGate {
    let gate = try GrepGate(fixture.repo)
    addTeardownBlock { gate.close() }
    return gate
  }

  func search(_ search: ProjectSearch, _ pattern: String) {
    search.setPattern(pattern)
    search.search()
    pumpMain(until: { search.phase == .done }, "検索が終わる")
  }

  func paths(_ search: ProjectSearch) -> [String] { search.results.files.map(\.path) }

  func replace(_ document: EditorDocument, _ range: NSRange, with text: String) {
    document.surface.selectedRange = range
    document.surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: text)
  }

  func testResultsAreGroupedByFileInPathOrder() throws {
    let f = try fixture()
    try f.repo.write("b.txt", "x needle\n")
    try f.repo.write("a10.txt", "needle needle\n")
    try f.repo.write("a2.txt", "\n  needle\n")
    try f.repo.write("sub/c.txt", "needle\n")

    search(f.search, "needle")

    XCTAssertEqual(paths(f.search), ["a2.txt", "a10.txt", "b.txt", "sub/c.txt"])
    XCTAssertEqual(f.search.results.total, 5)
    let a2 = try XCTUnwrap(f.search.results["a2.txt"]?.matches.first)
    XCTAssertEqual(a2.line, 1)
    XCTAssertEqual(a2.column, NSRange(location: 2, length: 6))
    XCTAssertEqual(a2.preview, SearchPreview(before: "", match: "needle", after: ""))
    XCTAssertNil(f.search.error)
  }

  func testAnOpenDocumentIsSearchedWithItsUnsavedText() throws {
    let f = try fixture()
    try f.repo.write("a.txt", "needle on disk\n")
    let document = try f.session.open(f.repo.url("a.txt"), as: .pinned)
    replace(
      document, NSRange(location: 0, length: document.text.length), with: "x\nneedle unsaved\n")

    search(f.search, "needle")

    let file = try XCTUnwrap(f.search.results["a.txt"])
    XCTAssertEqual(paths(f.search), ["a.txt"], "同じファイルは 1 つ")
    XCTAssertEqual(file.matches.map(\.line), [1])
    XCTAssertEqual(file.matches.first?.preview.after, " unsaved")
    XCTAssertEqual(
      file.document, .init(ranges: [NSRange(location: 2, length: 6)], version: document.version))
  }

  func testTheDiskFindsOnlyWhatBothEnginesMatch() throws {
    let f = try fixture()
    let text = "STRASSE\n😀 ÄRGER\n"
    try f.repo.write("disk.txt", text)
    try f.repo.write("open.txt", text)
    _ = try f.session.open(f.repo.url("open.txt"), as: .pinned)

    search(f.search, "ärger")
    XCTAssertEqual(paths(f.search), ["disk.txt", "open.txt"])
    for path in ["disk.txt", "open.txt"] {
      let match = try XCTUnwrap(f.search.results[path]?.matches.first, path)
      XCTAssertEqual(match.line, 1, path)
      XCTAssertEqual(match.column, NSRange(location: 3, length: 5), "\(path): 行の中の位置は UTF-16")
    }

    search(f.search, "straße")
    XCTAssertEqual(paths(f.search), ["open.txt"])
  }

  func testThePreviousResultsStayUntilTheNewResultsArrive() throws {
    let f = try fixture()
    try f.repo.write("n.txt", "needle\n")
    try f.repo.write("o.txt", "other\n")
    var typed: (@MainActor () -> Void)?
    f.search.typingDelay.schedule = { _, fire in typed = fire }
    search(f.search, "needle")

    f.search.setPattern("other")
    XCTAssertEqual(f.search.phase, .done, "打鍵はすぐには探さない")
    try XCTUnwrap(typed)()
    XCTAssertEqual(f.search.phase, .searching)
    XCTAssertEqual(paths(f.search), ["n.txt"], "打鍵の検索: 届くまで前の結果が残る")
    pumpMain(until: { f.search.phase == .done })
    XCTAssertEqual(paths(f.search), ["o.txt"])

    f.search.toggle(.matchCase)
    XCTAssertEqual(paths(f.search), ["o.txt"], "切替の検索: 届くまで前の結果が残る")
    pumpMain(until: { f.search.phase == .done })

    f.search.setPattern("needle")
    f.search.search()
    XCTAssertEqual(paths(f.search), ["o.txt"], "Enter の検索: 届くまで前の結果が残る")
    pumpMain(until: { f.search.phase == .done })
    XCTAssertEqual(paths(f.search), ["n.txt"])
  }

  func testAnOpenDocumentWithoutMatchesDoesNotReplaceThePreviousResults() throws {
    let f = try fixture()
    try f.repo.write("n.txt", "needle\n")
    try f.repo.write("o.txt", "other\n")
    try f.repo.write("open.txt", "nothing here\n")
    _ = try f.session.open(f.repo.url("open.txt"), as: .pinned)
    search(f.search, "needle")
    let gate = try gate(f)

    f.search.setPattern("other")
    f.search.search()
    pumpMain(until: { GrepGate.isGrepRunning }, "git が走る")
    XCTAssertTrue(
      holds(for: ProjectSearchRun.batchInterval * 3) { paths(f.search) == ["n.txt"] },
      "開いている文書の結果（一致 0）では置き換えない")
    gate.open()
    pumpMain(until: { f.search.phase == .done })
    XCTAssertEqual(paths(f.search), ["o.txt"])
  }

  func testStoppingBeforeAnyNewResultArrivesDropsThePreviousResults() throws {
    let f = try fixture()
    try f.repo.write("n.txt", "needle\n")
    try f.repo.write("o.txt", "other\n")
    var typed: (@MainActor () -> Void)?
    f.search.typingDelay.schedule = { _, fire in typed = fire }
    search(f.search, "needle")

    f.search.setPattern("other")
    try XCTUnwrap(typed)()
    f.search.stop()
    XCTAssertEqual(f.search.phase, .done)
    XCTAssertTrue(f.search.results.isEmpty)
    XCTAssertTrue(holds(for: 0.3) { f.search.results.isEmpty }, "止めた検索の結果は後から届かない")
  }

  func testDismissStopsOnlyASlowSearchAndOtherwiseLeavesThePanel() throws {
    let f = try fixture()
    try f.repo.write("disk.txt", "needle\n")
    _ = try gate(f)
    var slow: (@MainActor () -> Void)?
    f.search.slowDelay.schedule = { _, fire in slow = fire }
    var leaves = 0
    f.search.onLeave = { leaves += 1 }

    f.search.setPattern("needle")
    f.search.search()
    pumpMain(until: { GrepGate.isGrepRunning }, "git が走る")
    XCTAssertFalse(f.search.stopsOnDismiss)
    f.search.dismiss()
    XCTAssertEqual(leaves, 1, "2 秒までは離れる")
    XCTAssertEqual(f.search.phase, .searching, "走っている検索は止めない")

    try XCTUnwrap(slow)()
    XCTAssertTrue(f.search.stopsOnDismiss, "2 秒を超えた検索")
    f.search.dismiss(isRepeat: true)
    XCTAssertEqual(f.search.phase, .slow, "キーリピートでは止めない")
    f.search.dismiss()
    XCTAssertEqual(f.search.phase, .done, "2 秒を超えた検索は止める")
    XCTAssertEqual(leaves, 1, "止めるときは離れない")
    pumpMain(until: { !GrepGate.isGrepRunning }, "止めた git は終わる")

    XCTAssertFalse(f.search.stopsOnDismiss)
    f.search.dismiss(isRepeat: true)
    XCTAssertEqual(leaves, 1, "キーリピートでは離れない")
    f.search.dismiss()
    XCTAssertEqual(leaves, 2, "止めた後は離れる")
  }

  func testStoppingKeepsWhatArrivedAndStopsGit() throws {
    let f = try fixture()
    try f.repo.write("open.txt", "needle\n")
    try f.repo.write("disk.txt", "needle\n")
    _ = try f.session.open(f.repo.url("open.txt"), as: .pinned)
    _ = try gate(f)
    var slow: (@MainActor () -> Void)?
    f.search.slowDelay.schedule = { _, fire in slow = fire }

    f.search.setPattern("needle")
    f.search.search()
    pumpMain(until: { GrepGate.isGrepRunning }, "git が走る")
    pumpMain(until: { paths(f.search) == ["open.txt"] }, "開いている文書の結果が先に届く")
    try XCTUnwrap(slow)()
    XCTAssertEqual(f.search.phase, .slow, "2 秒を超えた検索")

    f.search.stop()
    XCTAssertEqual(f.search.phase, .done)
    XCTAssertEqual(paths(f.search), ["open.txt"])
    XCTAssertNil(f.search.error)
    pumpMain(until: { !GrepGate.isGrepRunning }, "止めた git は終わる")
  }

  func testTheSearchsGitRunsBelowTheDefaultPriority() throws {
    let f = try fixture()
    try f.repo.write("a.txt", "needle\n")
    let gate = try gate(f)
    f.search.setPattern("needle")
    f.search.search()
    pumpMain(until: { GrepGate.isGrepRunning }, "git が走る")
    let priority = try XCTUnwrap(GrepGate.grepPriority)
    XCTAssertLessThan(priority, 31, "既定の QoS（pri 31）より低い")
    gate.open()
    pumpMain(until: { f.search.phase == .done })
  }

  func testClosingTheTabStopsItsGit() throws {
    let f = try fixture()
    _ = try gate(f)
    var search: ProjectSearch? = ProjectSearch(root: f.repo.root)
    search?.setPattern("needle")
    search?.search()
    pumpMain(until: { GrepGate.isGrepRunning }, "git が走る")
    search = nil
    pumpMain(until: { !GrepGate.isGrepRunning }, "閉じたタブの git は終わる")
  }

  func testASilentSearchIsNotCut() throws {
    let clock = ManualClock()
    let f = try fixture(runner: GitRunner(clock: clock.waits))
    try f.repo.write("n.txt", "needle\n")
    let gate = try gate(f)

    f.search.setPattern("needle")
    f.search.search()
    pumpMain(until: { GrepGate.isGrepRunning }, "git が走る")
    let grep = try XCTUnwrap(clock.awaitSleeper(until: nil), "git の待ち手は期限なしで眠る")
    clock.advance(by: 86_400)
    XCTAssertTrue(clock.isAsleep(grep), "無出力が打ち切りの上限を超えても、git の待ち手は眠ったまま")
    gate.open()
    pumpMain(until: { f.search.phase == .done })
    XCTAssertEqual(paths(f.search), ["n.txt"])
    XCTAssertNil(f.search.error)
  }

  func testTheLimitEndsTheSearchWithoutAnError() throws {
    let f = try fixture()
    try f.repo.write("many.txt", String(repeating: "x\n", count: 25_000))

    search(f.search, "x")

    XCTAssertEqual(f.search.results.total, ProjectSearchResults.limit)
    XCTAssertTrue(f.search.results.isLimited)
    XCTAssertNil(f.search.error)
  }

  func testQueryErrors() throws {
    let f = try fixture()
    try f.repo.write("n.txt", "needle\n")
    search(f.search, "needle")

    f.search.toggle(.regex)
    f.search.setPattern("(")
    f.search.search()
    XCTAssertEqual(f.search.error, .invalidPattern, "ICU が断った式は探さない")
    XCTAssertEqual(f.search.phase, .idle)
    XCTAssertTrue(f.search.results.isEmpty)

    search(f.search, "(?w)needle")
    guard case .disk(.refused(let reason)) = f.search.error else {
      return XCTFail("git だけが断った式は git の理由: \(String(describing: f.search.error))")
    }
    XCTAssertTrue(reason.hasPrefix("fatal:"), reason)

    let gone = ProjectSearch(root: f.repo.root + "/gone")
    search(gone, "needle")
    XCTAssertEqual(gone.error, .disk(.couldNotStart), "git を起動できない")
  }

  func testTypingWaitsAndEmptyingThePatternStopsAndClears() throws {
    let f = try fixture()
    try f.repo.write("n.txt", "needle\n")
    var typed: (@MainActor () -> Void)?
    f.search.typingDelay.schedule = { _, fire in typed = fire }

    f.search.setPattern("needle")
    XCTAssertEqual(f.search.phase, .idle, "打つのが止まるまで探さない")
    try XCTUnwrap(typed)()
    pumpMain(until: { f.search.phase == .done })
    XCTAssertEqual(paths(f.search), ["n.txt"])

    f.search.setPattern("")
    XCTAssertEqual(f.search.phase, .idle)
    XCTAssertTrue(f.search.results.isEmpty)
  }

  func testEditingADocumentDuringTheSearchKeepsItsResults() throws {
    let f = try fixture()
    try f.repo.write("open.txt", "needle\n")
    let document = try f.session.open(f.repo.url("open.txt"), as: .pinned)

    f.search.setPattern("needle")
    f.search.search()
    replace(document, NSRange(location: 0, length: 0), with: "needle ")
    pumpMain(until: {
      f.search.phase == .done && f.search.results["open.txt"]?.document?.version == document.version
    })
    XCTAssertEqual(
      f.search.results["open.txt"]?.document?.ranges,
      [NSRange(location: 0, length: 6), NSRange(location: 7, length: 6)])
  }

  func testADocumentOpenedDuringTheSearchIsSearchedFromItsText() throws {
    let f = try fixture()
    try f.repo.write("b.txt", "needle\n")
    let gate = try gate(f)

    f.search.setPattern("needle")
    f.search.search()
    pumpMain(until: { GrepGate.isGrepRunning }, "git が走る")
    let document = try f.session.open(f.repo.url("b.txt"), as: .pinned)
    replace(document, NSRange(location: 0, length: 0), with: "needle ")
    gate.open()

    pumpMain(until: {
      f.search.phase == .done && f.search.results["b.txt"]?.document?.version == document.version
    })
    XCTAssertEqual(f.search.results["b.txt"]?.count, 2, "保存前の中身で探し直す")
  }
}
