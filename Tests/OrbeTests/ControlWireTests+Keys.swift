import Foundation
import XCTest

@testable import Orbe

extension ControlWireTests {
  func testTheVerbTableIsTheSocketMethods() {
    let listed = Set(validRequests(FakeControlTarget()).map(\.method))
    XCTAssertEqual(
      Set(ControlServer.verbs.keys), listed.union(["wait_for_event"]).union(silentMethods))
  }

  private var silentMethods: Set<String> {
    Set(
      ControlServer.verbs.compactMap { method, verb in
        if case .silent = verb.reply { return method }
        return nil
      })
  }

  private func answeringRequests(_ fake: FakeControlTarget) -> [(
    method: String, params: [String: Any]
  )] {
    validRequests(fake) + [("wait_for_event", ["timeoutMs": 1])]
  }

  private func message(_ response: [String: Any]?) -> String? {
    (response?["error"] as? [String: Any])?["message"] as? String
  }

  func testEveryVerbRejectsAKeyItDoesNotTake() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    for (index, entry) in answeringRequests(fake).enumerated() {
      var params = entry.params
      params["partKey"] = "judge"
      let response = wire.request(id: index, method: entry.method, params: params)
      XCTAssertEqual(errorCode(response), -32602, entry.method)
      XCTAssertEqual(message(response), "unknown partKey", entry.method)
    }
  }

  func testAKeyNotTakenChangesNothing() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    _ = wire.request(
      id: 1, method: "create_workspace", params: ["name": "a", "root": "/tmp"])
    _ = wire.request(
      id: 2, method: "spawn", params: ["dir": "/tmp"])

    XCTAssertTrue(fake.createdWorkspaces.isEmpty, "既定のディレクトリで作らない")
    XCTAssertTrue(fake.spawns.isEmpty, "ホームで開かない")
  }

  func testEveryArgumentOfEveryVerbRejectsAValueOfTheWrongType() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    var id = 0

    for entry in answeringRequests(fake) {
      guard let verb = ControlServer.verbs[entry.method] else {
        XCTFail("\(entry.method) が表に無い")
        continue
      }
      for (key, type) in verb.params {
        guard let wrong = Self.wrongValue(for: type) else { continue }
        var params = entry.params
        if key != "tabId", params["tabId"] != nil { params["tabId"] = 999_999 }
        params[key] = wrong
        id += 1
        let response = wire.request(id: id, method: entry.method, params: params)
        XCTAssertEqual(errorCode(response), -32602, "\(entry.method).\(key)")
        let guidance = type == .jsonObject ? ": must be an object" : ""
        XCTAssertEqual(message(response), "invalid \(key)\(guidance)", "\(entry.method).\(key)")
      }
    }
  }

  private static func wrongValue(for type: ControlParamType) -> Any? {
    switch type {
    case .int: "1"
    case .bool: 1
    case .string, .workspaceId, .runId, .dateTime, .absolutePath: 1
    case .strings, .objects, .jsonObject: "x"
    case .any, .json: nil
    case .clearable(let type): wrongValue(for: type)
    }
  }

  func testCwdAndRootPathTakeOnlyAbsolutePaths() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    var id = 0

    for entry in validRequests(fake) {
      for key in ["cwd", "rootPath"] where entry.params[key] != nil {
        for path in ["src", "~/src", ""] {
          var params = entry.params
          params[key] = path
          id += 1
          let response = wire.request(id: id, method: entry.method, params: params)
          let label = "\(entry.method).\(key) \(path.debugDescription)"
          XCTAssertEqual(errorCode(response), -32602, label)
          XCTAssertEqual(message(response), "invalid \(key): must be an absolute path", label)
        }
      }
    }

    XCTAssertTrue(fake.spawns.isEmpty, "タブを開かない")
    XCTAssertTrue(fake.agentSpawns.isEmpty, "エージェントを起こさない")
    XCTAssertTrue(fake.createdWorkspaces.isEmpty, "workspace を作らない")
    XCTAssertTrue(fake.workspaceRoots.isEmpty, "root を変えない")
  }

  func testParamsMustBeAnObject() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    for (index, params) in ([[1], 1, "x", true, NSNull()] as [Any]).enumerated() {
      wire.send(["jsonrpc": "2.0", "id": index, "method": "list_workspaces", "params": params])
      let response = wire.nextResponse()
      XCTAssertEqual(errorCode(response), -32602, "\(params)")
      XCTAssertEqual(message(response), "invalid params", "\(params)")
    }
    wire.send(["jsonrpc": "2.0", "id": 9, "method": "no_such_verb", "params": [1]])
    XCTAssertEqual(errorCode(wire.nextResponse()), -32601, "method 名だけで決まる")
  }

  func testTheEnvelopeRejectsWhatItDoesNotTake() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    wire.send([
      "jsonrpc": "2.0", "id": 1, "method": "list_tabs", "param": ["workspaceId": Self.workspace],
    ])
    XCTAssertEqual(message(wire.nextResponse()), "unknown param", "params の省略と読んで全タブを返さない")
    wire.send([
      "jsonrpc": "2.0", "id": 2, "method": "spawn", "params": ["cwd": "/tmp"], "select": false,
    ])
    XCTAssertEqual(message(wire.nextResponse()), "unknown select", "引数の省略と読んでタブを選ばない")
    wire.send(["jsonrpc": "2.0", "id": 3, "method": "no_such_verb", "param": [:]])
    XCTAssertEqual(errorCode(wire.nextResponse()), -32601)
    for (id, fromJob) in [(4, 1), (5, "true"), (6, NSNull())] as [(Int, Any)] {
      wire.send(["jsonrpc": "2.0", "id": id, "method": "spawn", "fromJob": fromJob])
      let response = wire.nextResponse()
      XCTAssertEqual(errorCode(response), -32602, "\(fromJob)")
      XCTAssertEqual(message(response), "invalid fromJob", "\(fromJob)")
    }
    XCTAssertTrue(fake.tabLists.isEmpty)
    XCTAssertTrue(fake.spawns.isEmpty)
  }

  func testEnvelopeFromJobReachesTabOpeningVerbs() {
    struct TabOpener {
      let method: String
      let params: [String: Any]
      let values: () -> [Bool]
    }
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let tabOpeners = [
      TabOpener(method: "spawn", params: [:], values: { fake.spawns.map(\.openedByJob) }),
      TabOpener(
        method: "spawn_agent", params: ["command": "codex"],
        values: { fake.agentSpawns.map(\.openedByJob) }),
      TabOpener(
        method: "resume_agent", params: ["command": "codex", "sessionId": "sess-1"],
        values: { fake.agentSpawns.map(\.openedByJob) }),
      TabOpener(
        method: "restore_sessions", params: ["sessionIds": ["sess-1"]],
        values: { fake.restoredSessions.map(\.openedByJob) }),
      TabOpener(
        method: "create_workspace", params: ["name": "wsp"],
        values: { fake.createdWorkspaces.map(\.openedByJob) }),
    ]
    var id = 0

    for entry in tabOpeners {
      let before = entry.values().count
      for fromJob in [nil, false, true] as [Bool?] {
        id += 1
        var envelope: [String: Any] = [
          "jsonrpc": "2.0", "id": id, "method": entry.method, "params": entry.params,
        ]
        if let fromJob { envelope["fromJob"] = fromJob }
        wire.send(envelope)
        let response = wire.nextResponse()
        XCTAssertNil(
          response?["error"],
          "\(entry.method) fromJob=\(fromJob.map(String.init) ?? "omitted")")
      }
      XCTAssertEqual(Array(entry.values().dropFirst(before)), [false, false, true], entry.method)
    }

    for fromJob in [false, true] {
      id += 1
      wire.send(["jsonrpc": "2.0", "id": id, "method": "list_workspaces", "fromJob": fromJob])
      XCTAssertNil(wire.nextResponse()?["error"], "list_workspaces fromJob=\(fromJob)")
    }
  }

  func testAWrongTypeIsRefusedBeforeAnInvalidValue() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    for (index, entry) in [
      ("spawn_agent", ["timeoutMs": 0, "cwd": 1], "cwd"),
      (
        "resume_agent",
        ["command": "codex", "sessionId": "s", "timeoutMs": 0, "workspaceId": 1], "workspaceId"
      ),
    ].enumerated() {
      let response = wire.request(id: index, method: entry.0, params: entry.1)
      XCTAssertEqual(message(response), "invalid \(entry.2)", "\(entry.0) \(entry.1)")
    }
  }

  func testSilentVerbsWriteNothingForRequestsTheyRefuse() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    for method in silentMethods {
      let refused: [Any] = [["tabId": fake.tabId, "partKey": 1], ["tabId": "\(fake.tabId)"], 1]
      for params in refused {
        wire.send(["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
      }
      wire.send([
        "jsonrpc": "2.0", "id": 2, "method": method, "params": ["tabId": fake.tabId],
        "tabId": fake.tabId,
      ])
    }
    wire.barrier()
  }
}
