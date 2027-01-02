import AppKit
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class ViewOnlyRefitTests: OrbeTestCase {
  override func setUpWithError() throws {
    try super.setUpWithError()
    try stageCuratedDefaults()
  }

  private static func grid(
    _ columns: UInt16, _ rows: UInt16, isInControl: Bool = false, controller: String? = nil
  ) -> HostMessage {
    .grid(
      TerminalGrid(
        columns: columns, rows: rows, isInControl: isInControl, controller: controller))
  }

  func testTheHistoryIsRequestedOnceAfterTheLastScreenThatWasNotRequested() {
    let delayed = LockedBox<[() -> Void]>([])
    let screen = screenInWindow(afterHistoryDelay: { work in delayed.mutate { $0.append(work) } })
    pumpMain(until: { screen.screenRequests.count == 2 }, "続けて履歴を求める")
    XCTAssertEqual(screen.screenRequests.map(\.historyRows), [0, 2_000])
    for _ in 1...3 { screen.host.send(.state(.blank), .output(Array("new".utf8)), .screenEnd) }
    pumpMain(until: { delayed.get().count == 3 }, "画面が 3 つ届く")

    delayed.get().dropLast().forEach { $0() }
    screen.view.surface?.setVisible(false)
    pumpMain(until: { screen.host.requests.last == .setVisible(false) }, "要求の目印")
    XCTAssertEqual(screen.screenRequests.count, 2, "次の画面が届いているのに求めている")
    delayed.get().last?()

    pumpMain(until: { screen.screenRequests.count > 2 }, "履歴を求め直す")
    XCTAssertEqual(screen.screenRequests.last?.historyRows, 2_000)
  }

  func testOneScreenIsRequestedAtATimeWhileTheSizeKeepsChanging() {
    let screen = screenInWindow()
    pumpMain(until: { screen.screenRequests.count == 2 }, "続けて履歴を求める")
    screen.answersScreenRequests = false
    let sizes = { screen.screenRequests.dropFirst(2).map { [$0.size.columns, $0.size.rows] } }

    screen.host.send(Self.grid(30, 10))
    pumpMain(until: { sizes().count == 1 }, "新しい大きさで求める")
    screen.host.send(Self.grid(40, 12))
    pumpMain(until: { screen.gridSize?.columns == 40 }, "次の大きさに合わせる")
    nextTurn()
    XCTAssertEqual(sizes(), [[30, 10]], "前の答えが届く前に求めている")
    screen.host.send(Self.grid(40, 12))

    pumpMain(until: { sizes().count > 1 }, "最新の大きさで求め直す")
    XCTAssertEqual(sizes(), [[30, 10], [40, 12]])
    screen.host.send(.state(.blank), .output(Array("latest".utf8)))
    nextTurn()
    XCTAssertFalse(screen.text.contains("latest"), "そろう前に描いている")
    screen.host.send(.screenEnd)
    screen.waitForText("latest")
  }

  func testOnlyAnAdditionalScreenIsRequestedAgainWhenItIsShown() {
    let additional = screenInWindow()
    pumpMain(until: { additional.screenRequests.count == 2 }, "続けて履歴を求める")
    for isVisible in [false, true] { additional.view.surface?.setVisible(isVisible) }
    pumpMain(until: { additional.screenRequests.count > 2 }, "表示に戻すと求め直す")

    let main = screenInWindow(isAdditional: false, grid: nil)
    for isVisible in [false, true, false] { main.view.surface?.setVisible(isVisible) }
    let visibilities = [false, true, false].map(ScreenMessage.setVisible)
    pumpMain(until: { main.host.requests.suffix(3) == visibilities[...] }, "主の画面は求めない")
  }

  func testTheExitIsReportedAfterTheScreenInTheLastSize() {
    let screen = screenInWindow()
    pumpMain(until: { screen.screenRequests.count == 2 }, "続けて履歴を求める")
    screen.answersScreenRequests = false
    let exit = ShellExit(status: .code(0), runtime: .seconds(10))

    screen.host.send(Self.grid(30, 10), .exited(exit))
    pumpMain(until: { screen.screenRequests.count == 3 }, "最後の画面を求める")
    nextTurn()
    XCTAssertFalse(screen.events.contains(.exited(exit)))
    screen.answersScreenRequests = true
    screen.host.send(.state(.blank), .output(Array("last".utf8)), .screenEnd)

    pumpMain(until: { screen.events.contains(.exited(exit)) }, "終了を知らせる")
    XCTAssertTrue(screen.text.contains("last"), screen.text)
  }

  func testResizingTheWindowTakesVacantControlAtTheUsualFontSize() throws {
    try assertResizingTakesVacantControl { screen in
      let next = [TerminalReport.commandEnd(receivedAt: nil)]
      screen.host.send(.reports(next))
      pumpMain(until: { screen.events.contains(.reports(next)) }, "大きさの知らせを反映する")
      XCTAssertEqual(screen.gridSize?.columns, 200)
    }
  }

  func testResizingTheWindowTakesVacantControlBeforeTheVacancyIsApplied() throws {
    try assertResizingTakesVacantControl { screen in
      XCTAssertTrue(sleepUntil(10) { screen.view.surface?.screen.isControlVacant == true })
    }
  }

  private func assertResizingTakesVacantControl(
    after waitForVacancy: (ScreenInWindow) -> Void, line: UInt = #line
  ) throws {
    let screen = screenInWindow(isAdditional: false, grid: nil)
    let usual = try XCTUnwrap(screen.gridSize)
    XCTAssertEqual(screen.sizesInWindow.last, usual, line: line)
    let sizesInWindow = screen.sizesInWindow.count
    screen.host.send(Self.grid(200, 60, controller: "別の画面"))
    pumpMain(until: { screen.gridSize?.columns == 200 }, "端末の大きさに合わせる", line: line)
    screen.view.setFrameSize(NSSize(width: 700, height: 400))
    XCTAssertEqual(screen.gridSize?.columns, 200, line: line)
    pumpMain(until: { screen.toldSizes.last == screen.gridSize }, "合わせた大きさを知らせる", line: line)
    let told = screen.toldSizes.count
    screen.host.send(Self.grid(200, 60))
    waitForVacancy(screen)
    XCTAssertEqual(screen.view.surface?.screen.isControlVacant, true, line: line)

    screen.view.setFrameSize(NSSize(width: 600, height: 400))

    pumpMain(until: { screen.toldSizes.count > told }, "大きさを知らせる", line: line)
    let size = screen.toldSizes[told]
    XCTAssertEqual(
      [size.cellWidth, size.cellHeight], [usual.cellWidth, usual.cellHeight], line: line)
    XCTAssertEqual(
      screen.sizesInWindow.count, sizesInWindow, "合わせた大きさで、次の端末を起動する", line: line)
    screen.host.send(Self.grid(size.columns, size.rows, isInControl: true))
    pumpMain(until: { screen.sizesInWindow.last == size }, "ふだんの大きさに戻る", line: line)
    XCTAssertEqual(screen.gridSize, size, line: line)
  }
}

extension ScreenInWindow {
  fileprivate var toldSizes: [TerminalSize] {
    host.requests.compactMap { request in
      switch request {
      case .resize(let size), .requestScreen(let size, _, _): size
      default: nil
      }
    }
  }
}
