import Foundation
import XCTest

@testable import Orbe

extension WindowControllerControlTests {
  @MainActor private func showCandidate(_ value: String, for typed: String, in view: SurfaceView) {
    let popup = CompletionController(translucency: ChromeTranslucency())
    popup.update(
      buffer: "git \(typed)",
      result: CompletionResult(
        choices: [
          CompletionChoice(value: value, description: "", insertValue: nil, type: "subcommand")
        ], replaceLength: typed.count, query: typed, commandPath: ["git"]),
      replaceStart: 4, replaceEnd: 4 + typed.count)
    view.completion = popup
    view.completionAppliedSeq = view.completionRequestSeq
  }

  @MainActor func testCompletionAcceptAppliesTheCandidateShownInItsTab() throws {
    let wc = try restore(
      activeWorkspace: 0, [tabbed("main", tabs: [Self.plainTab, Self.plainTab])])
    let (tab, other) = (wc.current.tabs[0], wc.current.tabs[1])
    let view = try XCTUnwrap(wc.surfaceView(of: tab))
    let wire = ControlWire(target: nil)
    ControlServer.shared.connect(wc)
    defer { wire.teardown() }
    func accept(_ params: [String: Any]) -> [String: Any]? {
      wire.request(id: 1, method: "completion_accept", params: params)?["result"] as? [String: Any]
    }

    for (advance, buffer) in [(nil, "git checkout "), (false, "git checkout")] as [(Bool?, String)]
    {
      showCandidate("checkout", for: "che", in: view)
      XCTAssertTrue(accept(["tabId": other.id])?["buffer"] is NSNull, "候補を出していないタブ")
      var params: [String: Any] = ["tabId": tab.id]
      params["advance"] = advance
      let accepted = accept(params)
      XCTAssertEqual(accepted?["buffer"] as? String, buffer)
      XCTAssertEqual(accepted?["cursor"] as? Int, buffer.count)
      XCTAssertTrue(accept(params)?["buffer"] is NSNull, "確定した候補は残らない")
    }

    showCandidate("checkout", for: "che", in: view)
    wire.send([
      "jsonrpc": "2.0", "id": 2, "method": "completion_update",
      "params": ["tabId": tab.id, "buffer": "git comm", "cursor": 8],
    ])
    XCTAssertTrue(
      accept(["tabId": tab.id])?["buffer"] is NSNull, "候補が、最後に届いた入力のものでない")

    wire.send([
      "jsonrpc": "2.0", "id": 3, "method": "completion_end", "params": ["tabId": tab.id],
    ])
    wire.barrier()
    XCTAssertNil(view.completion)
  }

  @MainActor func testCompletionAcceptFindsOnlyATerminalInTheTabRow() throws {
    let wc = try restore(
      activeWorkspace: 0,
      [
        tabbed("main", tabs: [Self.plainTab, .harness(cwd: "/tmp", conversationId: UUID())]),
        tabbed("background"),
      ])
    let harness = wc.current.tabs[1].id
    let home = try XCTUnwrap(wc.store.home).tab.id
    let unopened = wc.workspaces[1].tabs[0].id
    let wire = ControlWire(target: nil)
    ControlServer.shared.connect(wc)
    defer { wire.teardown() }

    let refusals: KeyValuePairs<Int?, ControlError> = [
      nil: ControlError(code: -32004, message: "tab not found"),
      home: ControlError(code: -32004, message: "tab not found"),
      harness: ControlError(code: -32000, message: "tab is not a terminal"),
    ]
    for (tabId, refusal) in refusals {
      var params: [String: Any] = [:]
      params["tabId"] = tabId
      let response = wire.request(id: 1, method: "completion_accept", params: params)
      let error = response?["error"] as? [String: Any]
      XCTAssertEqual(error?["code"] as? Int, refusal.code, refusal.message)
      XCTAssertEqual(error?["message"] as? String, refusal.message)
    }
    let unshown = wire.request(id: 9, method: "completion_accept", params: ["tabId": unopened])
    XCTAssertTrue((unshown?["result"] as? [String: Any])?["buffer"] is NSNull)

    wire.send([
      "jsonrpc": "2.0", "id": 10, "method": "completion_update",
      "params": ["tabId": harness, "buffer": "git ", "cursor": 4],
    ])
    wire.send([
      "jsonrpc": "2.0", "id": 11, "method": "completion_end", "params": ["tabId": harness],
    ])
    wire.barrier()
  }
}
