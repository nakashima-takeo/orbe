import AppKit
import XCTest

@testable import Orbe

extension WindowControllerControlTests {
  func testPromptIsRefusedOnlyWhileTheAgentIsWorkingOrWaiting() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main")])
    let tab = try XCTUnwrap(wc.current.tabs.first)
    XCTAssertNotNil(tab.surface!.surfacePtr, "前提: アクティブ WS のタブは mount 済み")

    for busy in ["working", "waiting"] {
      setReportedState(tab, busy)
      let refusal = wc.controlPromptAgent(tab: tab, terminal: tab.terminalBody!, text: "hello")
      XCTAssertEqual(refusal?.code, -32000, "\(busy) のエージェントへは送らない")
      XCTAssertEqual(
        refusal?.message, "agent busy (state: \(busy); answer a waiting agent with send_key)",
        "拒否の文言は現在の state と send_key への導線を含む")
    }

    for open in ["idle", "done"] {
      setReportedState(tab, open)
      XCTAssertNil(
        wc.controlPromptAgent(tab: tab, terminal: tab.terminalBody!, text: "hello"), "\(open) には送れる"
      )
    }
    clearAgentState(tab)
    XCTAssertNil(
      wc.controlPromptAgent(tab: tab, terminal: tab.terminalBody!, text: "hello"), "報告の無いタブにも送れる")
  }

  func testPromptToAnUnmountedTabIsRefused() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main"), tabbed("dormant")])
    let tab = try XCTUnwrap(wc.regularWorkspaces.last?.tabs.first)
    XCTAssertNil(tab.surface!.surfacePtr, "前提: 休眠 WS のタブは surface を持たない")

    let refusal = wc.controlPromptAgent(tab: tab, terminal: tab.terminalBody!, text: "hello")

    XCTAssertEqual(refusal?.code, -32000)
    XCTAssertEqual(refusal?.message, "tab not mounted")
  }
}
