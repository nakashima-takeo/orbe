import Observation
import OrbeJobCore
import XCTest

@testable import Orbe

@MainActor
final class AttentionStoreTests: OrbeTestCase {

  private let anyDwell: TimeInterval = 7
  private let stateChangedAt = Date()

  private func row(
    tabId: Int = 1, state: String = "waiting", message: String? = nil,
    inquirySessionId: String? = nil
  ) -> AttentionRow {
    AttentionRow(
      source: .tab(tabId), workspaceName: "ws", title: "tab", state: state, message: message,
      stateChangedAt: stateChangedAt, inquirySessionId: inquirySessionId)
  }

  func testTransientFollowsTheLatestRowWithoutRenewingTheArrival() throws {
    let store = AttentionStore()
    let initial = row()
    store.apply(rows: [initial])
    store.noteTransient(.tab(initial), dwell: anyDwell)
    let arrival = try XCTUnwrap(store.transient)
    let renamed = AttentionRow(
      source: .tab(1), workspaceName: "開発", title: "設計", state: "waiting", message: nil,
      stateChangedAt: stateChangedAt)

    for updated in [
      renamed, row(message: "承認待ち"), row(message: "実行の許可"),
      row(message: "実行の許可", inquirySessionId: "s2"),
    ] {
      store.apply(rows: [row(tabId: 2), updated])

      let pill = try XCTUnwrap(store.transient)
      XCTAssertEqual(pill.row, updated)
      XCTAssertEqual(pill.arrivedAt, arrival.arrivedAt)
      XCTAssertEqual(pill.arrivedCount, arrival.arrivedCount)
      XCTAssertEqual(pill.expiresAt, arrival.expiresAt)
      XCTAssertFalse(pill.retracted)
    }
  }

  func testOnlyChangesToTheDisplayedRowNotifyTransientObservers() {
    let store = AttentionStore()
    let displayed = row()
    store.apply(rows: [row(tabId: 2), displayed])
    store.noteTransient(.tab(displayed), dwell: anyDwell)
    let changed = LockedBox(false)
    withObservationTracking {
      _ = store.transient?.content
    } onChange: {
      changed.set(true)
    }

    store.apply(rows: [row(tabId: 2, message: "承認待ち"), displayed])
    XCTAssertFalse(changed.get())
    XCTAssertEqual(store.transient?.row, displayed)

    store.apply(rows: [row(message: "確認待ち")])
    XCTAssertTrue(changed.get())
    XCTAssertEqual(store.transient?.retracted, false)
  }

  func testRetractionKeepsTheLastRowEvenIfTheTabReturnsToWaiting() {
    let waiting = row(message: "承認待ち")
    for rows in [[], [row(state: "done")], [row(tabId: 2)]] {
      let store = AttentionStore()
      store.noteTransient(.tab(row()), dwell: anyDwell)
      store.apply(rows: [waiting])

      store.apply(rows: rows)
      XCTAssertEqual(store.transient?.retracted, true, "\(rows)")
      XCTAssertEqual(store.transient?.row, waiting, "\(rows)")

      store.apply(rows: [row(message: "別の要求")])
      XCTAssertEqual(store.transient?.retracted, true, "\(rows)")
      XCTAssertEqual(store.transient?.row, waiting, "\(rows)")
    }
  }

  func testRowUpdatesDoNotReopenThePillOrReplaceAJobNotice() {
    let store = AttentionStore()
    let waiting = row()
    store.apply(rows: [waiting])
    XCTAssertNil(store.transient)

    store.noteTransient(.tab(waiting), dwell: anyDwell)
    store.transient = nil
    store.apply(rows: [row(message: "承認待ち")])
    XCTAssertNil(store.transient)

    let notice = JobNotice(
      job: JobKey(workspace: UUID(), id: "build"), name: "ビルド", event: .failed(run: UUID()))
    store.noteTransient(.job(notice, status: "失敗"), dwell: anyDwell)
    store.apply(rows: [row(message: "別の要求")])
    XCTAssertEqual(store.transient?.jobNotice, notice)
    XCTAssertEqual(store.transient?.retracted, false)
  }
}
