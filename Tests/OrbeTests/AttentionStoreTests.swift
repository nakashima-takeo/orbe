import XCTest

@testable import Orbe

@MainActor
final class AttentionStoreTests: OrbeTestCase {

  private let anyDwell: TimeInterval = 7

  private func row(tabId: Int, state: String, message: String? = nil) -> AttentionRow {
    AttentionRow(
      tabId: tabId, workspaceName: "ws", tabTitle: "tab", state: state, message: message,
      stateChangedAt: Date())
  }

  func testTransientSurvivesWhileProjected() {
    let store = AttentionStore()
    store.apply(rows: [row(tabId: 1, state: "waiting", message: "q")])
    store.noteTransient(.tab(row(tabId: 1, state: "waiting", message: "q")), dwell: anyDwell)
    store.apply(rows: [row(tabId: 1, state: "waiting", message: "別の文言")])
    XCTAssertEqual(store.transient?.row?.tabId, 1)
    XCTAssertEqual(store.transient?.row?.message, "q", "行が残っている間の中身は更新しない")
    XCTAssertEqual(store.transient?.retracted, false)
    store.apply(rows: [row(tabId: 2, state: "done"), row(tabId: 1, state: "waiting")])
    XCTAssertEqual(store.transient?.retracted, false, "別のタブの行が加わっても取り下げない")
    store.apply(rows: [row(tabId: 1, state: "waiting")])
    XCTAssertEqual(store.transient?.retracted, false, "別のタブの行が消えても取り下げない")
  }

  func testTransientWithdrawnWhenSameTabChangesState() {
    let store = AttentionStore()
    store.noteTransient(.tab(row(tabId: 1, state: "waiting")), dwell: anyDwell)
    store.apply(rows: [row(tabId: 1, state: "done")])
    XCTAssertEqual(store.transient?.retracted, true)
  }

  func testTransientWithdrawnWhenRowGone() {
    let store = AttentionStore()
    store.noteTransient(.tab(row(tabId: 1, state: "waiting")), dwell: anyDwell)
    store.apply(rows: [])
    XCTAssertEqual(store.transient?.retracted, true)
    XCTAssertEqual(store.transient?.row?.tabId, 1, "収縮を描き切るまで中身は残る")
  }

  func testRetractionIsStickyAcrossFurtherApplies() {
    let store = AttentionStore()
    store.noteTransient(.tab(row(tabId: 1, state: "waiting")), dwell: anyDwell)
    store.apply(rows: [])
    store.apply(rows: [row(tabId: 1, state: "waiting")])
    XCTAssertEqual(store.transient?.retracted, true)
  }
}
