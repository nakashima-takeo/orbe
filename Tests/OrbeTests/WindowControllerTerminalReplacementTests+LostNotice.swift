import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerTerminalReplacementTests {
  func testTheNoticeAppearsOnlyWhenAShellWasLostAndAllowsQuitting() throws {
    let wc = try restore(tabCounts: [1], window: OrbeWindowFake())
    pumpMain(until: { terminals.allSatisfy(\.isInWindow) }, "前提: タブの画面がウィンドウに載っている")

    lose([], showsNotice: true)
    XCTAssertNil(wc.window.attachedSheet, "失われたシェルが無いのに知らせている")
    lose(terminals, showsNotice: false)
    XCTAssertNil(wc.window.attachedSheet)
    lose([try XCTUnwrap(terminals.last)], showsNotice: true)

    let sheet = try XCTUnwrap(wc.window.attachedSheet)
    XCTAssertFalse(sheet.preventsApplicationTerminationWhenModal)

    lose([try XCTUnwrap(terminals.last)], showsNotice: true)
    wc.window.endSheet(sheet)
    XCTAssertNil(wc.window.attachedSheet, "同じ知らせが重なっている")
    lose([try XCTUnwrap(terminals.last)], showsNotice: true)
    XCTAssertNotNil(wc.window.attachedSheet)
  }

  @MainActor func testTheNoticeWaitsUntilTheScreenOpensAndAppearsOnce() throws {
    let window = OrbeWindowFake()
    let wc = try restore(tabCounts: [1], window: window)
    pumpMain(until: { terminals.allSatisfy(\.isInWindow) }, "前提: タブの画面がウィンドウに載っている")
    let delegate = AppDelegate(launchMode: .interactive)
    delegate.windowController = wc
    let unhide = {
      delegate.applicationDidUnhide(Notification(name: NSApplication.didUnhideNotification))
    }
    let openings: [(name: String, open: () -> Void)] = [
      (
        "開いてからキーになる",
        {
          window.isScreenOpen = true
          window.isKey = true
        }
      ),
      (
        "開く前にキーになる",
        {
          window.isKey = true
          XCTAssertNil(window.attachedSheet, "閉じた画面に知らせを出している")
          window.isScreenOpen = true
          unhide()
        }
      ),
    ]
    for (name, open) in openings {
      window.isKey = false
      window.isScreenOpen = false
      let count = terminals.count
      for _ in 0..<2 { lose([try XCTUnwrap(terminals.last)], showsNotice: true) }
      XCTAssertNil(window.attachedSheet, "閉じた画面に知らせを出している: \(name)")
      XCTAssertEqual(terminals.count, count + 2, "画面を閉じている間に、端末を開き直していない: \(name)")

      open()

      window.endSheet(try XCTUnwrap(window.attachedSheet, "画面を開いても知らせない: \(name)"))
      window.isKey = false
      window.isKey = true
      unhide()
      XCTAssertNil(window.attachedSheet, "同じ知らせを 2 回出している: \(name)")
    }
  }

  func testWithoutUILostTerminalsAreReopenedWithoutTheNotice() throws {
    let wc = try restore(tabCounts: [1], window: OrbeWindowFake(), presentsUI: false)
    pumpMain(until: { terminals.allSatisfy(\.isInWindow) }, "前提: タブの画面がウィンドウに載っている")

    lose(terminals, showsNotice: true)

    XCTAssertNil(wc.window.attachedSheet)
    pumpMain(
      until: { terminals.count == 2 && terminals[1].launches.count == 1 }, "失われた端末が開き直らない")
  }
}
