import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension ControlWireTests {
  private static let workspaceRow = RemoteState.Workspace(
    id: FakeControlTarget.workspaceId, name: "main", rootPath: "/tmp", order: 0)

  private func state(_ titles: [Int: String]) -> RemoteState {
    RemoteState(
      workspaces: [Self.workspaceRow],
      tabs: titles.sorted { $0.key < $1.key }.enumerated().map { order, entry in
        RemoteState.Tab(
          tabId: entry.key, workspaceId: Self.workspaceRow.id, order: order, title: entry.value,
          kind: "terminal", agent: nil, agentState: nil, stateChangedAt: nil, message: nil,
          dormant: false, heldByJob: false, acceptsInstruction: false)
      }, requests: [])
  }

  private func row(_ id: Int, _ title: String, order: Int = 0) -> [String: Any] {
    [
      "tabId": id, "workspaceId": Self.workspace, "order": order, "title": title,
      "kind": "terminal", "dormant": false, "heldByJob": false, "acceptsInstruction": false,
    ]
  }

  private func publish(_ state: RemoteState, from fake: FakeControlTarget) {
    fake.remoteState = state
    ControlServer.shared.remoteStateDidChange()
    settle()
  }

  private func settle() {
    nextTurn()
    ControlServer.shared.queue.sync {}
  }

  private func watch(_ wire: ControlWire) {
    wire.send(["jsonrpc": "2.0", "id": 1, "method": "watch_state"])
  }

  private func titles(_ message: [String: Any]?) throws -> [Int: String] {
    let state = try decodeRemote(RemoteState.self, from: message?["result"])
    return Dictionary(uniqueKeysWithValues: state.tabs.map { ($0.tabId, $0.title) })
  }

  private func changedTitles(_ message: [String: Any]?) throws -> [Int: String] {
    XCTAssertEqual(message?["method"] as? String, "state_changed", "\(message ?? [:])")
    let change = try decodeRemote(RemoteStateChange.self, from: message?["params"])
    return Dictionary(uniqueKeysWithValues: change.tabs.changed.map { ($0.tabId, $0.title) })
  }

  func testWatchStateAnswersEverythingAndThenSendsWhatChanged() throws {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    fake.remoteState = state([1: "a", 2: "b"])

    watch(wire)
    let response = try XCTUnwrap(wire.nextResponse())
    var result = try XCTUnwrap(response["result"] as? [String: Any])
    XCTAssertEqual(response["id"] as? Int, 1)
    XCTAssertNotNil(result.removeValue(forKey: "seq"))
    XCTAssertEqual(
      result as NSDictionary,
      [
        "workspaces": [["id": Self.workspace, "name": "main", "rootPath": "/tmp", "order": 0]],
        "tabs": [row(1, "a"), row(2, "b", order: 1)],
        "requests": [Any](),
      ])

    publish(state([2: "c"]), from: fake)
    XCTAssertEqual(
      try XCTUnwrap(wire.nextResponse()) as NSDictionary,
      [
        "jsonrpc": "2.0", "method": "state_changed",
        "params": [
          "workspaces": ["changed": [Any](), "removed": [Any]()],
          "tabs": ["changed": [row(2, "c")], "removed": [1]],
          "requests": ["changed": [Any](), "removed": [Any]()],
        ],
      ])

    publish(state([2: "c"]), from: fake)
    wire.barrier()
  }

  func testOnlyAConnectionThatWatchesReceivesChanges() throws {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let watching = ControlWire(sharingServerWith: wire)

    publish(state([1: "a"]), from: fake)
    XCTAssertEqual(fake.remoteStateCount, 0, "見ている接続が無い間は、全体を作らない")

    watch(watching)
    _ = watching.nextResponse()
    XCTAssertEqual(fake.remoteStateCount, 1)
    fake.remoteState = state([1: "b"])
    for _ in 0..<5 { ControlServer.shared.remoteStateDidChange() }
    settle()
    XCTAssertEqual(try changedTitles(watching.nextResponse()), [1: "b"])
    XCTAssertEqual(fake.remoteStateCount, 2, "続けて起きた変化は、1 回にまとめる")
    wire.barrier()

    watching.teardown()
    pumpMain(
      until: { !ControlServer.shared.isRemoteStateWatched.withLock { $0 } }, "閉じた接続を見ている扱いのままにする")
    publish(state([1: "c"]), from: fake)
    XCTAssertEqual(fake.remoteStateCount, 2)
  }

  func testAChangeDuringTheFirstAnswerFollowsIt() throws {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    fake.remoteState = state([1: "a"])
    let next = state([1: "b"])
    fake.onRemoteStateBuilt = { [unowned fake] in
      fake.onRemoteStateBuilt = nil
      fake.remoteState = next
      ControlServer.shared.remoteStateDidChange()
    }

    watch(wire)

    XCTAssertEqual(try titles(wire.nextResponse()), [1: "a"])
    XCTAssertEqual(try changedTitles(wire.nextResponse()), [1: "b"])
  }

  func testAskingAgainNeverGoesBackToAnOlderState() throws {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let large = String(repeating: "a", count: 1 << 16)
    fake.remoteState = state([1: large])
    watch(wire)
    pumpMain(until: { fake.remoteStateCount == 1 }, "最初の全体に答えない")
    settle()
    publish(state([1: "b"]), from: fake)
    fake.remoteState = state([1: "c"])

    watch(wire)
    pumpMain(until: { fake.remoteStateCount == 3 }, "取り直しに答えない")
    settle()

    XCTAssertEqual(try titles(wire.nextResponse()), [1: large])
    XCTAssertEqual(try titles(wire.nextResponse()), [1: "c"])
    wire.barrier()
  }

  func testAConnectionThatDoesNotReadGetsOnlyTheLatestAndDelaysNoOne() throws {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let slow = ControlWire(sharingServerWith: wire)
    defer { slow.teardown() }
    let large = String(repeating: "a", count: 1 << 16)
    fake.remoteState = state([1: large, 2: "0"])
    watch(slow)
    pumpMain(until: { fake.remoteStateCount == 1 }, "最初の全体に答えない")
    settle()
    watch(wire)
    _ = wire.nextResponse()

    for count in 1...100 {
      publish(state([1: large, 2: "\(count)"]), from: fake)
      XCTAssertEqual(try changedTitles(wire.nextResponse()), [2: "\(count)"])
    }

    XCTAssertEqual(try titles(slow.nextResponse())[2], "0")
    XCTAssertEqual(try changedTitles(slow.nextResponse()), [2: "100"])
    slow.barrier()
  }

  func testWatchStateWithoutAnAppIsAnError() {
    let wire = startWireWithoutTarget()
    watch(wire)
    XCTAssertNotNil(errorCode(wire.nextResponse()))
  }
}
