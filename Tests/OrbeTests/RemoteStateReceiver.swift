import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class RemoteStateReceiver {
  private let wire: ControlWire
  private let first: ControlWire
  private var workspaces: [UUID: RemoteState.Workspace] = [:]
  private var tabs: [Int: RemoteState.Tab] = [:]
  private var requestRows: [String: RemoteRequest] = [:]
  private(set) var changes: [RemoteStateChange] = []

  init(sharingServerWith first: ControlWire) throws {
    self.first = first
    wire = ControlWire(sharingServerWith: first)
    try watch()
  }

  func close() { wire.teardown() }

  func watch() throws {
    let state = try Self.state(from: wire)
    workspaces = Dictionary(uniqueKeysWithValues: state.workspaces.map { ($0.id, $0) })
    tabs = Dictionary(uniqueKeysWithValues: state.tabs.map { ($0.id, $0) })
    requestRows = Dictionary(uniqueKeysWithValues: state.requests.map { ($0.id, $0) })
  }

  var state: RemoteState {
    RemoteState(
      workspaces: workspaces.values.sorted { $0.order < $1.order },
      tabs: tabs.values.sorted { a, b in
        (workspaces[a.workspaceId]?.order ?? .max, a.order)
          < (workspaces[b.workspaceId]?.order ?? .max, b.order)
      }, requests: requests)
  }

  var requests: [RemoteRequest] { Self.sorted(Array(requestRows.values)) }

  private static func sorted(_ requests: [RemoteRequest]) -> [RemoteRequest] {
    requests.sorted { ($0.raisedAt.milliseconds, $0.id) < ($1.raisedAt.milliseconds, $1.id) }
  }

  func tab(_ id: Int) -> RemoteState.Tab? { tabs[id] }

  func receive(file: StaticString = #filePath, line: UInt = #line) throws {
    wire.send(["jsonrpc": "2.0", "id": "drained", "method": "list_workspaces"])
    while let message = wire.nextResponse(file: file, line: line), message["id"] == nil {
      XCTAssertEqual(Set(message.keys), ["jsonrpc", "method", "params"], file: file, line: line)
      XCTAssertEqual(message["method"] as? String, "state_changed", file: file, line: line)
      let change = try decodeRemote(RemoteStateChange.self, from: message["params"])
      changes.append(change)
      apply(change)
    }
  }

  private func apply(_ change: RemoteStateChange) {
    for id in change.workspaces.removed {
      XCTAssertNotNil(workspaces.removeValue(forKey: id), "無い workspace を消した")
    }
    for id in change.tabs.removed {
      XCTAssertNotNil(tabs.removeValue(forKey: id), "無いタブを消した")
    }
    for id in change.requests.removed {
      XCTAssertNotNil(requestRows.removeValue(forKey: id), "無い問い合わせを消した")
    }
    for row in change.workspaces.changed {
      XCTAssertNotEqual(workspaces.updateValue(row, forKey: row.id), row, "変わっていない行が届いた")
    }
    for row in change.tabs.changed {
      XCTAssertNotEqual(tabs.updateValue(row, forKey: row.id), row, "変わっていない行が届いた")
    }
    for row in change.requests.changed {
      XCTAssertNotEqual(requestRows.updateValue(row, forKey: row.id), row, "変わっていない行が届いた")
    }
  }

  func assertFollows(
    _ operation: String, file: StaticString = #filePath, line: UInt = #line,
    _ perform: () throws -> Void
  ) throws {
    let before = changes.count
    try perform()
    var latest: RemoteState?
    let isFollowing = try waitUntil {
      try receive(file: file, line: line)
      latest = try currentState()
      return changes.count > before && state == latest
    }
    guard !isFollowing else { return }
    let received = changes.count - before
    XCTFail(
      "\(operation): 受けた変化 \(received) 件\n受けた側 \(state)\n今の全体 \(String(describing: latest))",
      file: file, line: line)
  }

  private func currentState() throws -> RemoteState {
    let other = ControlWire(sharingServerWith: first)
    defer { other.teardown() }
    return try Self.state(from: other)
  }

  private static func state(from wire: ControlWire) throws -> RemoteState {
    wire.send(["jsonrpc": "2.0", "id": "state", "method": "watch_state"])
    while let message = wire.nextResponse() {
      guard message["id"] as? String == "state" else { continue }
      let state = try decodeRemote(RemoteState.self, from: message["result"])
      return RemoteState(
        workspaces: state.workspaces, tabs: state.tabs, requests: sorted(state.requests))
    }
    throw CocoaError(.fileReadUnknown)
  }
}

func decodeRemote<Value: Decodable>(_ type: Value.Type, from object: Any?) throws -> Value {
  let data = try JSONSerialization.data(withJSONObject: XCTUnwrap(object))
  return try JSONDecoder().decode(type, from: data)
}
