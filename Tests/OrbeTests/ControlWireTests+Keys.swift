import Foundation
import XCTest

@testable import Orbe

/// 動詞の表が受け口の唯一の振り分けで、どの動詞も知らない鍵と型の違う値を場所付きで断ること。要求の封筒でも同じく断ることと、
/// 無応答の動詞が、断るべき要求に対して何もしないこと。
///
/// 壊れると何が起きるか: 書き損じた鍵や古い名前の鍵が黙って読み捨てられ、`spawn` が指定と違うディレクトリでタブを
/// 開く。型の違う値（`{"scrollback": "true"}`・`{"cwd": 123}`）が省略と読まれ、既定に倒れる。表にあって
/// ハンドラが読まない鍵は、型を違えても断られないので、ここで落ちる。
extension ControlWireTests {
  /// 表の動詞は、spec の socket メソッドの表（`validRequests`）と、そこに載らない待機・無応答の 3 つを合わせたものと過不足なく一致する。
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

  /// 応答する動詞と、その正しい params 一式（`wait_for_event` は最短の待ちに向ける）。
  private func answeringRequests(_ fake: FakeControlTarget) -> [(
    method: String, params: [String: Any]
  )] {
    validRequests(fake) + [("wait_for_event", ["timeoutMs": 1])]
  }

  private func message(_ response: [String: Any]?) -> String? {
    (response?["error"] as? [String: Any])?["message"] as? String
  }

  /// どの動詞も、受けない鍵を 1 つ足した要求を `-32602 unknown <鍵>` で断り、ハンドラへ渡さない。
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

  /// 知らない鍵で断った要求は何も変えない。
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

  /// どの動詞のどの引数も、型の違う値を `-32602 invalid <鍵>` で断る。宛先を解く前に断るので、タブを指す動詞には
  /// 無いタブを向けても型の断りが返る。ハンドラが読まない鍵はここで落ちる（読まれなければ断られない）。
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

  /// 型に合わない値。型を問わない値は無い。正しい値を隣の型へ移した値（整数には数字の文字列、文字列には数）にする——どの型にも
  /// ならない値だけだと、読みを片側へ緩める改変（CLI が文字列で送る `tabId` に合わせて数字の文字列を許すなど）が通る。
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

  /// `cwd` と `rootPath` は、どの動詞でも絶対パスだけを受ける。相対パス・`~` 始まり・空は `-32602` で断り、target へ渡さない。
  ///
  /// 壊れると何が起きるか: 要求には呼び出し元の cwd が載らないので、受けた相対パスはアプリの cwd から解決される。成功の応答を返したまま、
  /// タブとエージェントが指定と違う場所で動き、workspace の root も違う場所を指す。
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

  /// `params` はオブジェクトだけを受け、省いた要求は引数なし。知らない method は params の形によらず -32601。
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

  /// 封筒は `jsonrpc`・`id`・`method`・`params` だけを受け、書き損じた鍵を省略と読まない。知らない method は
  /// 封筒によらず -32601。
  func testTheEnvelopeRejectsKeysItDoesNotTake() {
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
    XCTAssertTrue(fake.tabLists.isEmpty)
    XCTAssertTrue(fake.spawns.isEmpty)
  }

  /// 型の違う値は、ほかの引数の値の不正（値域外・語彙の外）より先に断る。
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

  /// 無応答の動詞は、知らない鍵・型違い・オブジェクトでない params・形の誤った封筒でも応答を書かない。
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
