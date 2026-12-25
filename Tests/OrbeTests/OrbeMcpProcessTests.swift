import Darwin
import OrbeSessionLog
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実 `orbe-mcp` を子プロセスで起こし、MCP の `tools/call` → control.sock → 実 `WindowController`
/// までの導通と、`ControlWireTests` が固定できなかった `get_tab_text` の `scrollback` を測る。
///
/// 壊れると何が起きるか: MCP ブリッジがツール名を control のメソッドへ載せ替えられなくなっても、
/// `isError` の畳み込みが消えても、実タブへの注入・読み取りが no-op に倒れても、どのテストも
/// 落ちなくなる。AI から Orbe を駆動する MCP の口が黙って死に、気づくのは人が手で触ったときになる。
///
/// 重要: 実 `NSWindow` に `SurfaceView` を接続し、実タブでシェルを走らせる（GhosttyKit 必須）。
/// ヘッドレスな純ロジック検証ではない。
final class OrbeMcpProcessTests: OrbeTestCase {
  /// 前面 workspace のタブ id。`active` は workspace ごとに 1 枚立つので `list_tabs` の応答から
  /// 前面を選り分けられない——期待は in-process から取り、MCP 越しの `list_tabs` がそのタブを
  /// `active` で返すことの導通だけをここで確かめる。
  private func liveTabId(_ control: ControlProcess) throws -> Int {
    let expected = try XCTUnwrap(control.target.current.tabs.first, "タブが 1 つも無い").id
    let tabs = try XCTUnwrap(
      control.mcpJSON("list_tabs")["tabs"] as? [[String: Any]], "list_tabs が tabs を返さない")
    let live = tabs.first { $0["tabId"] as? Int == expected }
    XCTAssertEqual(live?["active"] as? Bool, true, "MCP 越しの list_tabs が前面タブを active で返す")
    return expected
  }

  /// タブへ 1 行流して実行させる（`send_text` はペースト相当で自己実行しないため enter を別送する）。
  private func runInTab(_ control: ControlProcess, tab: Int, command: String) {
    XCTAssertFalse(
      control.mcpCall("send_text", ["tabId": tab, "text": command]).isError, "send_text が失敗した")
    XCTAssertFalse(
      control.mcpCall("send_key", ["tabId": tab, "key": "enter"]).isError, "send_key が失敗した")
  }

  private func tabText(_ control: ControlProcess, tab: Int, scrollback: Bool = false) -> String {
    control.mcpJSON("get_tab_text", ["tabId": tab, "scrollback": scrollback])["text"] as? String
      ?? ""
  }

  /// 「シェルが実際に実行した」ことの証拠になるコマンドと目印。目印はコマンド行の中では 2 つの
  /// 文字列リテラルに割れているため、**連結された形はシェルが引用符除去を評価した出力にしか
  /// 現れない**。入力行がそのまま描き返されても目印にはならないので、判定はプロンプトのテーマや
  /// rc の描画挙動に依らない。
  private func executionProbe() -> (command: String, marker: String) {
    let id = String(format: "%08x", UInt32.random(in: 0...UInt32.max))
    return ("echo L4D\"\"ONE_\(id)", "L4DONE_\(id)")
  }

  /// 実行済みになるまで待つ。可視範囲は長い出力で流れるため scrollback 側で見る。
  private func waitForExecution(_ control: ControlProcess, tab: Int, marker: String) -> Bool {
    waitUntil(ControlProcess.tabSettleTimeout) {
      tabText(control, tab: tab, scrollback: true).contains(marker)
    }
  }

  /// `tools/list` のどのツールの説明も、claude がツールを探して読み込むときに説明を切る長さ（16,384 字）に収まる。超えると説明の
  /// 末尾が AI に届かない。
  func testEveryToolDescriptionFitsWhereClaudeCutsIt() {
    let claudeDescriptionLimit = 16_384
    for tool in ControlProcess.mcpToolsList() {
      let description = tool["description"] as? String ?? ""
      XCTAssertLessThanOrEqual(
        description.utf16.count, claudeDescriptionLimit,
        "\(tool["name"] ?? "") の説明が claude の切る長さを超えている")
    }
  }

  func testEveryLaunchListsTheToolsInTheSameText() {
    let request = #"{"jsonrpc": "2.0", "id": 1, "method": "tools/list"}"#
    let lists = (1...2).map { _ in
      ControlProcess.run(
        ControlProcess.executable("orbe-mcp"), [], env: ControlProcess.childEnv(),
        stdin: request + "\n"
      ).stdout
    }
    XCTAssertTrue(lists[0].contains("job_guide"), lists[0])
    XCTAssertTrue(lists[0] == lists[1], "起動のたびに、並びが変わる")
  }

  /// `tools/list` の description が写す既定・上限は control の正本（`WaitTimeout` / `SessionLogLimits`）と
  /// 同じ値。AI が timeoutMs・limit・一度に戻す件数を決める唯一の情報源なので、写しが古いと省略時の
  /// 待ち時間を誤って見積もり、上限を超えた要求を組む。数字の直後の区切りまで含めて比べる——部分一致だと
  /// 10000 → 1000 のような下げ方向のドリフトを取り逃す。
  func testToolsListDescriptionsMatchTheControlLimits() throws {
    let tools = ControlProcess.mcpToolsList()
    func tool(_ name: String) throws -> [String: Any] {
      try XCTUnwrap(tools.first { $0["name"] as? String == name }, "\(name) が tools/list に無い")
    }
    func description(_ tool: [String: Any], property: String? = nil) -> String {
      guard let property else { return tool["description"] as? String ?? "" }
      let properties = (tool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any]
      return (properties?[property] as? [String: Any])?["description"] as? String ?? ""
    }

    XCTAssertTrue(
      description(try tool("wait_for_event"), property: "timeoutMs")
        .contains("既定 \(WaitTimeout.eventDefaultMs)"),
      "wait_for_event の timeoutMs が WaitTimeout.eventDefaultMs と食い違っている")
    let prompt = try tool("prompt_agent")
    XCTAssertTrue(
      description(prompt).contains("既定 \(WaitTimeout.promptDefaultMs) ms")
        && description(prompt, property: "timeoutMs")
          .contains("既定 \(WaitTimeout.promptDefaultMs)・上限 \(WaitTimeout.maxMs)"),
      "prompt_agent の既定 / 上限が WaitTimeout と食い違っている: \(description(prompt))")
    for name in ["spawn_agent", "resume_agent"] {
      XCTAssertTrue(
        description(try tool(name), property: "timeoutMs")
          .contains("既定 \(WaitTimeout.launchDefaultMs)"),
        "\(name) の timeoutMs が WaitTimeout.launchDefaultMs と食い違っている")
    }

    let log = description(try tool("session_log"))
    XCTAssertTrue(log.contains("既定 \(SessionLogLimits.defaultLimit)（"), "limit の既定を写す")
    XCTAssertTrue(log.contains("上限 \(SessionLogLimits.maxLimit)。"), "limit の上限を写す")
    XCTAssertTrue(
      description(try tool("restore_sessions"), property: "sessionIds")
        .contains("\(SessionLogLimits.restoreMaxIds) 件"),
      "sessionIds の上限を写す")
  }

  /// workspaceId を取るツールは、どれも workspace の ID を文字列で受けると説明する。整数と説明すると、AI が送る値は
  /// どれも control に断られる。
  func testEveryWorkspaceIdIsDescribedAsAString() throws {
    var described: [String] = []
    for tool in ControlProcess.mcpToolsList() {
      let name = try XCTUnwrap(tool["name"] as? String)
      let properties =
        (tool["inputSchema"] as? [String: Any])?["properties"] as? [String: [String: Any]]
      guard let property = properties?["workspaceId"] else { continue }
      described.append(name)
      XCTAssertEqual(property["type"] as? String, "string", name)
    }
    XCTAssertFalse(described.isEmpty, "workspaceId を取るツールが無い")
  }

  /// どのツールの `inputSchema` の欄も、その動詞が受ける鍵（動詞の表の行）とちょうど一致する。orbe-mcp は本体に依れない
  /// 別ターゲットなので、片側だけ鍵を足すと、AI が書いたその鍵は control に知らない鍵として断られ、control だけに足した
  /// 鍵は AI に見えない。
  func testEveryToolListsExactlyTheKeysItsVerbTakes() throws {
    for tool in ControlProcess.mcpToolsList() {
      let name = try XCTUnwrap(tool["name"] as? String)
      let verb = try XCTUnwrap(ControlServer.verbs[name], "\(name) が動詞の表に無い")
      let properties = (tool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any]
      XCTAssertEqual(Set(properties?.keys ?? [:].keys), Set(verb.params.keys), name)
    }
  }

  func testEveryArgumentTheToolsListIsReadByControl() throws {
    let control = try startControlProcess()
    serveJobs(of: control)
    let tools = ControlProcess.mcpToolsList()
    XCTAssertFalse(tools.isEmpty, "tools/list が空")
    func takesAnyValue(_ tool: String, _ key: String) -> Bool {
      ControlServer.verbs[tool]?.params[key] == .json
    }
    func value(ofKey key: String, type: Any?, matching: Bool) -> Any {
      if ["workspaceId", "runId"].contains(key) { return matching ? UUID().uuidString : 1 }
      if ["scheduledAt", "startsAt"].contains(key) {
        return matching ? "2026-12-23T09:00:00+09:00" : 1
      }
      switch type as? String {
      case "integer": return matching ? 999_999 : "x"
      case "boolean": return matching ? false : "x"
      case "array": return matching ? [Any]() : "x"
      case "object": return matching ? [String: Any]() : "x"
      default: return matching ? "x" : 1
      }
    }

    for tool in tools {
      let name = try XCTUnwrap(tool["name"] as? String)
      let schema = try XCTUnwrap(tool["inputSchema"] as? [String: Any])
      let properties = schema["properties"] as? [String: [String: Any]] ?? [:]
      let required = schema["required"] as? [String] ?? []
      for (key, property) in properties where !takesAnyValue(name, key) {
        var arguments: [String: Any] = [:]
        for other in required where other != key {
          arguments[other] = value(ofKey: other, type: properties[other]?["type"], matching: true)
        }
        arguments[key] = value(ofKey: key, type: property["type"], matching: false)

        let call = control.mcpCall(name, arguments)

        XCTAssertTrue(
          call.isError && call.text.contains("invalid \(key)"),
          "\(name) の \(key) を control が読まない: \(call.text)")
      }
    }
  }

  /// 背景 workspace を `activate_workspace` すると、返る `tabIds` の先頭が実際に読めるタブになる
  /// （mount まで届いている）。fixture が背景 WS を必ず作るので、この検証は環境次第で省略されない。
  func testActivateBackgroundWorkspaceYieldsReadableTab() throws {
    let control = try startControlProcess()
    let workspaces = try XCTUnwrap(
      control.mcpJSON("list_workspaces")["workspaces"] as? [[String: Any]])
    let background = try XCTUnwrap(
      workspaces.first { $0["active"] as? Bool == false }, "背景 workspace が fixture に無い")
    let backgroundId = try XCTUnwrap(background["id"] as? String)

    let activated = control.mcpJSON("activate_workspace", ["workspaceId": backgroundId])
    let tabIds = try XCTUnwrap(activated["tabIds"] as? [Int], "activate が tabIds を返さない")
    let tab = try XCTUnwrap(tabIds.first, "activate 後も tabIds が空（タブが mount されていない）")

    XCTAssertTrue(
      waitUntil(ControlProcess.tabSettleTimeout) {
        !tabText(control, tab: tab).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      },
      "activate したタブ \(tab) の画面が空のまま（surface が生成されていない）")
  }

  /// `get_tab_text` の `scrollback` が効く。可視範囲を溢れる出力を流すと、`true` の結果は
  /// `false` の結果を真に含む（`false` で消えた古い行が `true` にだけ残る）。
  /// Fake target では `controlReadText` が surface 不在で nil を返すため、実 surface でしか測れない。
  func testGetTabTextScrollbackIncludesHistoryBeyondViewport() throws {
    let control = try startControlProcess()
    let tab = try liveTabId(control)

    let probe = executionProbe()
    // 先頭の `echo` は、`1` を必ず行頭から出すため。入力がプロンプトより先に届くと、行編集をしない dash では、最初の
    // 出力がプロンプトと同じ行に続く。
    runInTab(control, tab: tab, command: "echo; seq 1 200; \(probe.command)")
    XCTAssertTrue(
      waitForExecution(control, tab: tab, marker: probe.marker), "seq の出力が出切らない")

    let visible = tabText(control, tab: tab)
    let full = tabText(control, tab: tab, scrollback: true)
    XCTAssertFalse(
      visible.contains("\n1\n"), "可視範囲には最初の行が残らない（画面より長い出力を流した前提）")
    XCTAssertTrue(full.contains("\n1\n"), "scrollback:true は画面外へ流れた行を含む")
    XCTAssertGreaterThan(
      full.count, visible.count, "scrollback:true の方が長い（両者が同じなら真偽が効いていない）")
  }

  func testACutConnectionIsReportedAndTheBridgeKeepsAnswering() throws {
    let path = TestIsolation.stateDir.appendingPathComponent("control.sock").path
    let listener = try bindTemporaryUnixListener(at: path)
    let isDone = LockedBox(false)
    let hasStopped = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      while !isDone.get() {
        var arrival = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        if poll(&arrival, 1, 20) > 0 { Darwin.close(accept(listener, nil, nil)) }
      }
      hasStopped.signal()
    }
    defer {
      isDone.set(true)
      hasStopped.wait()
      Darwin.close(listener)
      unlink(path)
    }
    let bridge = try startMcpSession()

    for size in [10, 2_000_000] {
      let reply = try bridge.call(
        "send_text",
        ["tabId": .number(1), "text": .string(String(repeating: "x", count: size))])
      XCTAssertTrue(reply.isError)
      XCTAssertTrue(reply.text.hasPrefix("connection closed "), "\(size): \(reply.text)")
      XCTAssertTrue(reply.text.contains("Orbe may have quit"), "\(size): \(reply.text)")
    }

    _ = try bridge.awaitResult(of: bridge.send("ping"))
  }
}
