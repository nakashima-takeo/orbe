import Foundation
import OrbeRemoteWire
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension ClaudeRequestDeliveryTests {
  private var enter: TabTerminalFake.Input { .key(ControlKey.enter) }

  private func startWorking() throws {
    try terminal().applyReport(
      AgentHookReport(agent: "claude", state: "working", sessionId: "s-1"))
    try notice(.working)
  }

  private func askBySubagent(_ command: String) throws -> String {
    let id = UUID().uuidString
    try terminal().raise(.raised(id, subject: command, subagentId: "a-1"))
    return id
  }

  private func call(
    _ method: String, _ extra: [String: Any] = [:], file: StaticString = #filePath,
    line: UInt = #line
  ) -> [String: Any]? {
    let mac = connectToTheControlSocket()
    let params = ["tabId": 1].merging(extra) { $1 }
    return mac.request(id: 1, method: method, params: params, file: file, line: line)
  }

  private func errorMessage(_ response: [String: Any]?) -> String? {
    (response?["error"] as? [String: Any])?["message"] as? String
  }

  func testADeviceAnswersASubagentWhoseRequestIsNotOnTheScreen() throws {
    try startWorking()
    let id = try askBySubagent("ls")
    let hook = hold(id)
    XCTAssertEqual(try terminal().agentState, "waiting")
    XCTAssertEqual(try rows().map(\.requestId), [id])
    XCTAssertEqual(try rows().map(\.heading), ["ls"])
    let content: RemoteRequestContent = try phone.reply(to: "get_request", ["requestId": id])
    XCTAssertEqual(
      content.choices.map(\.optionId), ["allow_once", "reject"], "中断で止まるのは、サブエージェントだけ")

    try notice(.working)
    try terminal().applyReport(AgentHookReport(agent: "claude", state: "done", sessionId: "s-1"))
    clock.advance(by: 60)
    XCTAssertEqual(try rows().map(\.answerable), [true], "主会話が進んでも、待ったまま残る")

    XCTAssertEqual(try choose("allow_once", for: id), .accepted)
    XCTAssertEqual(try decision(from: hook)?["behavior"] as? String, "allow")
    XCTAssertEqual(try rows(), [])
    XCTAssertEqual(try terminal().agentState, "working")
  }

  func testARequestThatCannotStayHeldAppearsOnTheMac() throws {
    try startWorking()
    let tab = try XCTUnwrap(session.controlResolveTab(1))
    let device = try XCTUnwrap(mac.access.devices.first)
    let scenes: [(String, () throws -> Void)] = [
      ("タブを見る", { self.session.attention.screenDidChange(ScreenVisibility(isKey: true)) }),
      ("受け付けをオフにする", { self.mac.access.setEnabled(false) }),
      ("最後の登録を消す", { self.mac.access.remove(device.deviceKey) }),
      ("読む", { _ = self.call("get_tab_text") }),
      ("文を送る", { _ = self.call("send_text", ["text": "1"]) }),
      ("キーを送る", { _ = self.call("send_key", ["key": "enter"]) }),
      ("エージェントに問う", { _ = self.call("prompt_agent", ["text": "続けて"]) }),
    ]
    for (scene, appear) in scenes {
      session.attention.screenDidChange(ScreenVisibility())
      try mac.access.commit { $0.devices = [device] }
      mac.access.setEnabled(true)
      let id = try askBySubagent("ls")
      let hook = hold(id)
      try appear()
      XCTAssertNil(try decision(from: hook), scene)
      let row = try XCTUnwrap(rows().first, scene)
      XCTAssertEqual([row.requestId, row.reason], [id, "mac_only"], scene)

      try notice(.blocked, "approve Bash: ls")
      clock.advance(by: 60)
      XCTAssertEqual(try rows().map(\.requestId), [id], scene)
      XCTAssertEqual(tab.agentState, "waiting", scene)
      try notice(.working)
      XCTAssertEqual(try rows(), [], scene)
    }
  }

  func testAResetEndsTheRequestsThatAreNotOnTheScreen() throws {
    try startWorking()
    let tab = try XCTUnwrap(session.controlResolveTab(1))
    let (held, unconnected) = (try askBySubagent("ls"), try askBySubagent("pwd"))
    let hook = hold(held)
    tab.resetAgentState()
    XCTAssertNil(try decision(from: hook), "待つフックが残る")
    XCTAssertNil(try decision(from: connect(unconnected)), "後からつながったフックを待たせる")
    XCTAssertEqual(try rows(), [])
    XCTAssertEqual(tab.agentState, "idle")

    try notice(.blocked, "approve Bash: ls")
    XCTAssertEqual(tab.agentState, "waiting")
    clock.advance(by: 2)
    XCTAssertEqual(try rows().map(\.heading), ["approve Bash: ls"])
    try notice(.working)
    XCTAssertEqual(try rows(), [])
  }

  func testARequestIsNotHeldWhileNoDeviceCanAnswer() throws {
    mac.access.setEnabled(false)
    try startWorking()
    _ = try askBySubagent("ls")
    XCTAssertEqual(session.controlResolveTab(1)?.hasHeldRequest, false)
    try notice(.blocked, "permission prompt")
    try notice(.working)
    XCTAssertEqual(try rows(), [])
    XCTAssertEqual(try terminal().agentState, "working")
  }

  func testARequestInAWatchedTabIsNotHeldWhicheverArrivesFirst() throws {
    try startWorking()
    session.attention.screenDidChange(ScreenVisibility(isKey: true))
    let id = try askBySubagent("ls")
    XCTAssertNil(try decision(from: connect(id)), "始まりが先に届いた")

    let next = UUID().uuidString
    let hook = connect(next)
    XCTAssertNotNil(clock.awaitReservation(), "期限を予約しない")
    try terminal().raise(.raised(next, subject: "pwd", subagentId: "a-1"))
    XCTAssertNil(try decision(from: hook), "フックが先につながった")
  }

  func testNothingReadsOrTypesIntoATabBeforeItsRequestIsOnTheScreen() throws {
    let input = try XCTUnwrap(tabTerminals.made.first { $0.tabId == 1 })
    try startWorking()
    _ = hold(try askBySubagent("ls"))
    let unread =
      "confirmation not on the screen yet (read the tab again, then answer it with send_key)"
    for _ in 0..<2 {
      XCTAssertEqual(errorMessage(call("get_tab_text")), unread)
      XCTAssertEqual(errorMessage(call("send_text", ["text": "1"])), unread)
      XCTAssertEqual(errorMessage(call("send_key", ["key": "enter"])), unread)
      XCTAssertEqual(
        errorMessage(call("prompt_agent", ["text": "続けて"])),
        ControlError(.busy(state: "waiting")).message)
    }
    XCTAssertEqual(input.inputs, [])

    try notice(.blocked, "approve Bash: ls")
    XCTAssertNil(errorMessage(call("get_tab_text")))
    XCTAssertNil(errorMessage(call("send_key", ["key": "enter"])))
    XCTAssertEqual(input.inputs, [enter])

    let behind = hold(try askBySubagent("pwd"))
    XCTAssertNil(errorMessage(call("send_key", ["key": "enter"])), "画面には、別の確認がある")
    XCTAssertNil(try decision(from: behind))
  }

  func testARequestDecidedByAnotherHookEndsWithTheToolsOfTheSubagent() throws {
    try startWorking()
    let hook = hold(try askBySubagent("ls"))
    try terminal().endTools(of: "a-1")
    XCTAssertNil(try decision(from: hook), "待つフックが残る")
    XCTAssertEqual(try rows(), [])
    XCTAssertEqual(try terminal().agentState, "working")

    _ = hold(try askBySubagent("pwd"))
    XCTAssertNotNil(errorMessage(call("get_tab_text")))
    try terminal().endTools(of: "a-1")
    XCTAssertNil(errorMessage(call("get_tab_text")), "出ない確認のために、読めないまま残る")
    XCTAssertEqual(try rows(), [])
  }

  func testADeviceReadsATabWithoutShowingItsRequest() throws {
    try startWorking()
    let id = try askBySubagent("ls")
    let hook = hold(id)
    XCTAssertNil(errorMessage(try phone.call("get_tab_text", ["tabId": 1])))
    let instruction = SendInstructionRequest(tabId: 1, text: "続けて", requestId: UUID())
    try phone.refuses("send_instruction", instruction, with: -32000)
    XCTAssertEqual(try choose("reject", for: id), .accepted)
    XCTAssertEqual(try decision(from: hook)?["behavior"] as? String, "deny")
  }

  func testEachOfTheRequestsThatWaitTogetherIsAnsweredOnItsOwn() throws {
    try startWorking()
    let (one, two) = (try askBySubagent("ls"), try askBySubagent("pwd"))
    let main = try ask("make")
    let hooks = [hold(one), hold(two), hold(main)]
    XCTAssertEqual(Set(try rows().map(\.requestId)), [one, two, main])
    XCTAssertEqual(try choose("reject", for: two), .accepted)
    XCTAssertEqual(try decision(from: hooks[1])?["behavior"] as? String, "deny")
    try notice(.working)
    XCTAssertNil(try decision(from: hooks[2]), "Mac で主会話の確認に答えた")
    XCTAssertEqual(try rows().map(\.requestId), [one])
    XCTAssertEqual(try choose("allow_once", for: one), .accepted)
    XCTAssertEqual(try decision(from: hooks[0])?["behavior"] as? String, "allow")
  }

  func testARequestHeldWhenOrbeLeavesIsOnTheMacAfterReopening() throws {
    try startWorking()
    let id = try askBySubagent("ls")
    _ = hold(id)
    try reopenOrbe()
    try notice(.blocked, "approve Bash: ls")
    clock.advance(by: 60)
    XCTAssertEqual(try rows().map(\.requestId), [id])
    XCTAssertEqual(try rows().map(\.reason), ["mac_only"])
    XCTAssertEqual(try terminal().agentState, "waiting")
  }
}
