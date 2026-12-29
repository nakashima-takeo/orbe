import SwiftUI
import XCTest

@testable import Orbe

@MainActor
extension WorktreePaletteTests {

  private func staleSync(_ p: WorktreePaletteModel) throws -> WorktreeBranchSync {
    let item = try XCTUnwrap(p.items.first { $0.label == "release/0.9" })
    return try XCTUnwrap(item.sync)
  }

  func testEnterAndExitKeepTheListCursor() throws {
    let p = makeModel(.staleSample)
    let sync = try staleSync(p)
    p.select(try XCTUnwrap(p.items.firstIndex { $0.label == "release/0.9" }))
    p.enterRefresh(sync: sync, relativeDate: "1d ago")
    XCTAssertEqual(p.mode, .refresh)
    XCTAssertEqual(p.refresh?.choice, .refreshed)
    XCTAssertEqual(p.refresh?.phase, .choosing)

    p.moveRefresh(1)
    XCTAssertEqual(p.refresh?.choice, .asIs)
    p.moveRefresh(1)
    XCTAssertEqual(p.refresh?.choice, .refreshed, "2 行のトグル")

    p.exitRefresh()
    XCTAssertEqual(p.mode, .list)
    XCTAssertNil(p.refresh)
    XCTAssertEqual(p.selectedItem?.label, "release/0.9", "カーソルは入った行のまま")
  }

  func testConfirmDispatchesTheCursorChoice() throws {
    let p = makeModel(.staleSample)
    let sync = try staleSync(p)
    var settled: [(WorktreePaletteStaleChoice, WorktreeBranchSync)] = []
    p.onSettleStale = { settled.append(($0, $1)) }

    p.enterRefresh(sync: sync, relativeDate: "1d ago")
    p.confirmRefresh()
    XCTAssertEqual(settled.map(\.0), [.refreshed])
    XCTAssertEqual(settled.first?.1, sync)
    XCTAssertEqual(p.refresh?.phase, .updating)
    XCTAssertTrue(p.isBusy, "最新化中は入力を受け付けない")

    p.enterRefresh(sync: sync, relativeDate: "1d ago")
    p.moveRefresh(1)
    p.confirmRefresh()
    XCTAssertEqual(settled.map(\.0), [.refreshed, .asIs])
    XCTAssertEqual(p.refresh?.phase, .creating)
    XCTAssertTrue(p.isBusy)
  }

  func testEnterRepeatAfterEnteringDoesNotConfirm() throws {
    let p = makeModel(.staleSample)
    let sync = try staleSync(p)
    var settled: [WorktreePaletteStaleChoice] = []
    p.onSettleStale = { choice, _ in settled.append(choice) }
    p.enterRefresh(sync: sync, relativeDate: "1d ago")

    _ = WorktreePaletteCardKeys.handle(KeyInput(.return, isRepeat: true), model: p)
    XCTAssertEqual(p.refresh?.phase, .choosing)
    XCTAssertTrue(settled.isEmpty)

    _ = WorktreePaletteCardKeys.handle(KeyInput(.return), model: p)
    XCTAssertEqual(settled, [.refreshed])
  }

  func testBusyEscapeAndPostFailureRepeatStayOnRefreshUntilFreshPress() throws {
    let p = makeModel(.staleSample)
    let sync = try staleSync(p)
    var dismissed = 0
    p.onDismiss = { dismissed += 1 }
    p.enterRefresh(sync: sync, relativeDate: "1d ago")
    p.startRefresh()

    XCTAssertEqual(WorktreePaletteCardKeys.handle(KeyInput(.escape), model: p), .handled)
    XCTAssertEqual(p.mode, .refresh, "最新化中は esc で抜けない")

    p.refresh?.beginCreating()
    XCTAssertEqual(WorktreePaletteCardKeys.handle(KeyInput(.escape), model: p), .handled)
    XCTAssertEqual(p.mode, .refresh, "作成中も esc で抜けない")

    p.refresh?.fail(.fetch(.timedOut))
    XCTAssertEqual(
      WorktreePaletteCardKeys.handle(KeyInput(.escape, isRepeat: true), model: p), .handled)
    XCTAssertEqual(p.mode, .refresh, "失敗画面へ移った直後の esc リピートでは一覧へ戻らない")

    XCTAssertEqual(WorktreePaletteCardKeys.handle(KeyInput(.escape), model: p), .handled)
    XCTAssertEqual(p.mode, .list, "失敗画面で押し直した esc は一覧へ戻る")
    XCTAssertNil(p.refresh)
    XCTAssertEqual(dismissed, 0)
  }

  func testRowTapMovesTheCursorAndConfirms() throws {
    let p = makeModel(.staleSample)
    let sync = try staleSync(p)
    var settled: [WorktreePaletteStaleChoice] = []
    p.onSettleStale = { choice, _ in settled.append(choice) }

    p.enterRefresh(sync: sync, relativeDate: "1d ago")
    XCTAssertEqual(p.refresh?.choice, .refreshed)
    p.confirmRefresh(.asIs)
    XCTAssertEqual(settled, [.asIs])
    XCTAssertEqual(p.refresh?.choice, .asIs, "タップした行へ選択が移る")
    XCTAssertEqual(p.refresh?.phase, .creating)

    p.enterRefresh(sync: sync, relativeDate: "1d ago")
    p.moveRefresh(1)
    p.confirmRefresh(.refreshed)
    XCTAssertEqual(settled, [.asIs, .refreshed])
    XCTAssertEqual(p.refresh?.phase, .updating)
  }

  func testBusyIgnoresEveryKey() throws {
    let p = makeModel(.staleSample)
    let sync = try staleSync(p)
    var count = 0
    p.onSettleStale = { _, _ in count += 1 }
    p.enterRefresh(sync: sync, relativeDate: "1d ago")
    p.startRefresh()
    XCTAssertEqual(count, 1)

    p.moveRefresh(1)
    XCTAssertEqual(p.refresh?.choice, .refreshed)
    p.confirmRefresh()
    p.confirmRefresh(.asIs)
    p.retryRefresh()
    XCTAssertEqual(count, 1, "二重起動しない")
    p.exitRefresh()
    XCTAssertEqual(p.mode, .refresh, "esc でも抜けない")
  }

  func testHoverFollowsTheCursorThroughTheSharedModality() throws {
    let p = makeModel(.staleSample)
    let sync = try staleSync(p)
    var settled = 0
    p.onSettleStale = { _, _ in settled += 1 }
    p.enterRefresh(sync: sync, relativeDate: "1d ago")

    p.hoverRefresh(.asIs)
    XCTAssertEqual(p.refresh?.choice, .refreshed, "実マウス移動前は追従しない")
    p.inputModality = .pointer
    p.hoverRefresh(.asIs)
    XCTAssertEqual(p.refresh?.choice, .asIs, "ホバーで選択が追従する")
    XCTAssertEqual(settled, 0, "ホバーでは決定が走らない")

    p.moveRefresh(1)
    XCTAssertEqual(p.refresh?.choice, .refreshed)
    p.hoverRefresh(.asIs)
    XCTAssertEqual(p.refresh?.choice, .refreshed, "キー移動で .keyboard へ戻り、ホバーに奪われない")
  }

  func testHoverIsIgnoredWhileBusy() throws {
    let p = makeModel(.staleSample)
    let sync = try staleSync(p)
    p.enterRefresh(sync: sync, relativeDate: "1d ago")
    p.inputModality = .pointer
    p.startRefresh()
    p.hoverRefresh(.asIs)
    XCTAssertEqual(p.refresh?.choice, .refreshed, "最新化中は動かない")

    p.refresh?.beginCreating()
    p.hoverRefresh(.asIs)
    XCTAssertEqual(p.refresh?.choice, .refreshed, "作成中も動かない")
  }

  func testFailureFallsBackToAsIsAndCanRetry() throws {
    let p = makeModel(.staleSample)
    let sync = try staleSync(p)
    var choices: [WorktreePaletteStaleChoice] = []
    p.onSettleStale = { choice, _ in choices.append(choice) }
    p.enterRefresh(sync: sync, relativeDate: "1d ago")
    p.startRefresh()
    p.refresh?.fail(.fetch(.timedOut))
    XCTAssertEqual(p.refresh?.phase, .failed(.fetch(.timedOut)))
    XCTAssertEqual(p.refresh?.choice, .asIs)
    XCTAssertFalse(p.isBusy)

    p.retryRefresh()
    XCTAssertEqual(choices, [.refreshed, .refreshed])
    XCTAssertEqual(p.refresh?.choice, .refreshed, "再試行で行 0 へ戻る")
    XCTAssertEqual(p.refresh?.phase, .updating)

    p.refresh?.fail(.fastForward(nil))
    p.confirmRefresh(.refreshed)
    XCTAssertEqual(choices.count, 3, "行 0 のタップも再試行")

    p.enterRefresh(sync: sync, relativeDate: "1d ago")
    p.retryRefresh()
    XCTAssertEqual(choices.count, 3, "失敗していなければ r は効かない")
  }

  func testFailedPreparationReturnsToTheListWithTheReason() throws {
    let p = makeModel(.staleSample)
    let sync = try staleSync(p)
    p.enterRefresh(sync: sync, relativeDate: "1d ago")
    p.startRefresh()
    p.refresh?.beginCreating()
    p.failPreparation("fatal: boom")
    XCTAssertEqual(p.mode, .list)
    XCTAssertNil(p.refresh)
    XCTAssertEqual(p.errorMessage, "fatal: boom")
    XCTAssertFalse(p.isBusy)

    p.isPreparing = true
    p.failPreparation("nope")
    XCTAssertFalse(p.isPreparing)
    XCTAssertEqual(p.errorMessage, "nope")
    XCTAssertEqual(p.mode, .list)
  }
}
