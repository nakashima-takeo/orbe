import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension ProjectSearchPaneTests {
  struct Held {
    let hosted: Hosted
    let closeWindow: () -> Void
  }

  private func holding(released: Bool) throws -> Held {
    let hosted = try host(["a.txt": "needle\n", "b.txt": "needle\n"])
    searchAll(hosted, "needle")
    let list = try list(hosted)
    hosted.window.makeFirstResponder(list)
    var window: (() -> Void)?
    hosted.search.navigation.delay.schedule = { _, fire in window = fire }
    let arrow = String(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)!)
    hosted.search.select(RowID(path: "a.txt", match: nil))
    list.keyDown(with: .key(arrow, []))
    XCTAssertEqual(hosted.pane.document?.url, hosted.repo.url("a.txt"), "前提: 押し始めは開く")
    window?()
    list.keyDown(with: .key(arrow, [], isRepeat: true))
    list.keyDown(with: .key(arrow, [], isRepeat: true))
    XCTAssertEqual(hosted.search.selection, RowID(path: "b.txt", match: 0), "前提: b.txt を待っている")
    if released { list.keyUp(with: .keyRelease(arrow)) }
    hosted.pane.layoutSubtreeIfNeeded()
    return Held(hosted: hosted, closeWindow: { window?() })
  }

  private func assertTheWaitingMatchStaysClosed(
    _ held: Held, shows url: URL, _ message: String, line: UInt = #line
  ) {
    let hosted = held.hosted
    pumpMain(until: { hosted.pane.document?.url == url }, "\(message): 押したものが見える", line: line)
    let responder = hosted.window.firstResponder
    held.closeWindow()
    hosted.search.navigation.keyDidRelease()
    held.closeWindow()
    XCTAssertEqual(
      hosted.pane.document?.url, url, "\(message): 待っていた一致に入れ替わらない", line: line)
    XCTAssertTrue(hosted.window.firstResponder === responder, "\(message): 焦点は動かない", line: line)
    XCTAssertFalse(
      hosted.tab.group.editor.documents.contains { $0.url == hosted.repo.url("b.txt") },
      "\(message): 待っていた一致は開かない", line: line)
  }

  func testReleasingAfterHoldingDownOpensOnlyTheLastMatch() throws {
    let held = try holding(released: false)
    let hosted = held.hosted
    let list = try list(hosted)
    held.closeWindow()
    XCTAssertEqual(hosted.pane.document?.url, hosted.repo.url("a.txt"), "押している間は開かない")

    list.keyUp(with: .keyRelease(String(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)!)))
    XCTAssertEqual(hosted.pane.document?.url, hosted.repo.url("a.txt"), "離してすぐには開かない")
    held.closeWindow()
    XCTAssertEqual(
      hosted.pane.document?.url, hosted.repo.url("b.txt"),
      "離して窓が閉じたら、その場で最後の選択を開く。これが待たずに成り立たなくなれば、"
        + "testPressingAFileTabWhileHoldingDownDropsTheWaitingOpen と "
        + "testClosingATabWhileHoldingDownDropsTheWaitingOpen の確かめる時点も成り立たない")
    XCTAssertTrue(hosted.window.firstResponder === list, "遅れて開いても焦点は列のまま")
  }

  func testPressingTheBodyWhileHoldingDownDropsTheWaitingOpen() throws {
    for released in [false, true] {
      let held = try holding(released: released)
      let hosted = held.hosted
      placeOffscreen(hosted.window)
      let body = hosted.pane.bodyRect
      try click(hosted.pane, at: NSPoint(x: body.midX, y: body.midY))
      assertTheWaitingMatchStaysClosed(
        held, shows: hosted.repo.url("a.txt"), released ? "離した直後に本文" : "押したまま本文")
    }
  }
}
