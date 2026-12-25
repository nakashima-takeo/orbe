import OrbeSessionLog
import OrbeTestSupport
import XCTest

@testable import Orbe

final class OrbeMcpProcessTests: OrbeTestCase {
  private func liveTabId(_ control: ControlProcess) throws -> Int {
    let expected = try XCTUnwrap(control.target.current.tabs.first, "タブが 1 つも無い").id
    let tabs = try XCTUnwrap(
      control.mcpJSON("list_tabs")["tabs"] as? [[String: Any]], "list_tabs が tabs を返さない")
    let live = tabs.first { $0["tabId"] as? Int == expected }
    XCTAssertEqual(live?["active"] as? Bool, true, "MCP 越しの list_tabs が前面タブを active で返す")
    return expected
  }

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

  private func executionProbe() -> (command: String, marker: String) {
    let id = String(format: "%08x", UInt32.random(in: 0...UInt32.max))
    return ("echo L4D\"\"ONE_\(id)", "L4DONE_\(id)")
  }

  private func waitForExecution(_ control: ControlProcess, tab: Int, marker: String) -> Bool {
    waitUntil(ControlProcess.tabSettleTimeout) {
      tabText(control, tab: tab, scrollback: true).contains(marker)
    }
  }

  func testEveryToolDescriptionFitsWhereClaudeCutsIt() {
    let claudeDescriptionLimit = 16_384
    for tool in ControlProcess.mcpToolsList() {
      let description = tool["description"] as? String ?? ""
      XCTAssertLessThanOrEqual(
        description.utf16.count, claudeDescriptionLimit,
        "\(tool["name"] ?? "") の説明が claude の切る長さを超えている")
    }
  }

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
    let tools = ControlProcess.mcpToolsList()
    XCTAssertFalse(tools.isEmpty, "tools/list が空")
    func value(ofKey key: String, type: Any?, matching: Bool) -> Any {
      if key == "workspaceId" { return matching ? UUID().uuidString : 1 }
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
      for (key, property) in properties {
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

  func testGetTabTextScrollbackIncludesHistoryBeyondViewport() throws {
    let control = try startControlProcess()
    let tab = try liveTabId(control)

    let probe = executionProbe()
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
}
