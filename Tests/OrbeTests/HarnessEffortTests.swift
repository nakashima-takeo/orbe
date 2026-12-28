import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessEffortTests: HarnessEffortTestCase {
  func testConversationWithoutEffortSettingsSendsNoEffortRequest() throws {
    let hub = try openConversation()
    runTurn(in: hub)
    try switchModel(to: Self.large, in: hub)
    runTurn(in: hub)
    XCTAssertEqual(try Support.awaitMain { await hub.restoreDefaultEffort() }, .changed)

    XCTAssertEqual(sentEfforts(), [])
    XCTAssertFalse(requests.sent.contains("session/options"))
    XCTAssertEqual(usedEfforts(in: hub), [Self.cliSetting, Self.cliSetting])
  }

  func testNewConversationStartsWithTheEffortOfTheModelActuallyUsed() throws {
    try setDefault("medium", model: Self.small)
    try setDefault("low", model: Self.large)
    struct Case {
      let name: String
      var model: String?
      var chosenForSmall: String?
      var rejectedModel: String?
      let sent: [String]
    }
    let cases = [
      Case(name: "CLI の既定モデル", sent: ["effort=medium", "mode=auto"]),
      Case(
        name: "指定したモデル", model: Self.large,
        sent: ["model=fake-large", "effort=low", "mode=auto"]),
      Case(name: "開始前に選んだ値", chosenForSmall: "xhigh", sent: ["effort=xhigh", "mode=auto"]),
      Case(
        name: "別のモデルのために選んだ値", model: Self.large, chosenForSmall: "xhigh",
        sent: ["model=fake-large", "effort=low", "mode=auto"]),
      Case(
        name: "CLI が指定モデルを拒否", model: Self.large, rejectedModel: Self.large,
        sent: ["model=fake-large", "effort=medium", "mode=auto"]),
    ]
    for item in cases {
      requests.clear()
      _ = try openConversation(
        model: item.model, modelMode: .fallbackToCurrent, effort: item.chosenForSmall,
        launcher: launcher(item.rejectedModel.map { ["--reject-model", $0] } ?? []))
      XCTAssertEqual(requests.sent.filter { $0.contains("=") }, item.sent, item.name)
    }
  }

  func testConversationWithRequiredEffortStartsOnlyWithThatEffort() throws {
    try setDefault("medium", model: Self.large)
    let hub = try openConversation(model: Self.large, requiredEffort: "low")
    runTurn(in: hub)
    XCTAssertEqual(sentEfforts(), ["low"])
    XCTAssertEqual(usedEfforts(in: hub), ["low"])

    func unavailable(
      _ effort: String, _ model: String = HarnessEffortTests.small, selectable: [String]
    ) -> HarnessACPError {
      .effortUnavailable(
        HarnessUnavailableEffort(
          kind: .claude, model: model, effort: effort, selectable: selectable))
    }
    struct Case {
      let name: String
      var model = HarnessEffortTests.small
      var effort = "low"
      var efforts = HarnessEffortTests.bothModels
      var arguments: [String] = []
      let error: HarnessACPError
      var sent: [String] = []
    }
    let cases = [
      Case(
        name: "選択肢に無い値", model: Self.large, effort: "xhigh",
        error: unavailable("xhigh", Self.large, selectable: ["low", "medium", "high"])),
      Case(
        name: "claude の default", effort: "default",
        error: unavailable("default", selectable: ["low", "medium", "high", "xhigh"])),
      Case(
        name: "effort を変えられないモデル", model: Self.large, efforts: Self.onlySmall,
        error: unavailable("low", Self.large, selectable: [])),
      Case(
        name: "CLI が拒否", arguments: ["--reject-effort", "low"],
        error: .rpcError(
          method: "session/set_config_option", code: -32602, message: "unknown effort: low"),
        sent: ["low"]),
      Case(
        name: "別の値の適用", arguments: ["--apply-effort-instead", "medium"],
        error: .invalidResponse(
          method: "session/set_config_option", detail: HarnessMessages.requiredEffortMismatch),
        sent: ["low"]),
    ]
    for item in cases {
      requests.clear()
      XCTAssertThrowsError(
        try openConversation(
          model: item.model, requiredEffort: item.effort,
          launcher: launcher(item.arguments, efforts: item.efforts)), item.name
      ) { XCTAssertEqual($0 as? HarnessACPError, item.error, item.name) }
      XCTAssertEqual(sentEfforts(), item.sent, item.name)
    }
  }

  func testReopeningAConversationStartedWithRequiredEffortSurvivesARejection() throws {
    let hub = try openConversation(model: Self.small, requiredEffort: "low")
    runTurn(in: hub)

    restartApp()
    let reopened = try reopen(
      hub.conversationId, launcher: launcher(["--reject-effort", "low"]))
    XCTAssertEqual(sentEfforts(), ["low"])
    runTurn(in: reopened)
    XCTAssertEqual(try savedEffort(of: reopened), "low")
  }

  func testEffortIsJudgedOnlyFromKnownOptionsExceptTheClaudeDefault() {
    let options = ["low", "high"].map { HarnessEffortOption(value: $0, detail: nil) }
    func unavailability(
      _ effort: String, kind: HarnessAgentKind = .claude, in options: [HarnessEffortOption]?
    ) -> HarnessUnavailableEffort? {
      HarnessEffortChoice(kind: kind, model: "m", effort: effort).unavailability(in: options)
    }
    func unavailable(_ effort: String, selectable: [String]?) -> HarnessUnavailableEffort {
      HarnessUnavailableEffort(kind: .claude, model: "m", effort: effort, selectable: selectable)
    }

    XCTAssertNil(unavailability("low", in: options))
    XCTAssertEqual(
      unavailability("max", in: options), unavailable("max", selectable: ["low", "high"]))
    XCTAssertEqual(unavailability("max", in: []), unavailable("max", selectable: []))
    XCTAssertNil(unavailability("max", in: nil), "候補が不明な間は判断しない")
    XCTAssertEqual(
      unavailability("default", in: options), unavailable("default", selectable: ["low", "high"]))
    XCTAssertEqual(unavailability("default", in: nil), unavailable("default", selectable: nil))
    XCTAssertNil(unavailability("default", kind: .codex, in: nil))
  }

  func testChildUsesItsOwnDefaultAndLaterDefaultsDoNotReachRunningConversations() throws {
    try setDefault("medium")
    let hub = try openConversation(effort: "low")
    Support.prioritize(hub, Support.fake(.claude))
    hub.submitHuman(try Support.toolLine("Agent", ["prompt": "!say x"]))
    waitForChildOutcomes(1, in: hub)

    try setDefault("high")
    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say x"]))
    waitForChildOutcomes(2, in: hub)

    XCTAssertEqual(usedEfforts(in: hub, sessionId: "s2"), ["medium", "medium"])
    XCTAssertEqual(Set(usedEfforts(in: hub)), ["low"])
  }

  func testReopenedConversationKeepsItsEffortWhateverTheDefaultIs() throws {
    typealias Case = (kind: HarnessAgentKind, selected: String?)
    let cases: [Case] = [
      (.claude, "low"), (.codex, "low"), (.agy, "low"), (.claude, Self.cliSetting), (.claude, nil),
    ]
    let ids = try cases.map { item in
      let hub = try openConversation(item.kind)
      runTurn(in: hub)
      if let selected = item.selected { try select(selected, in: hub) }
      return hub.conversationId
    }

    restartApp()
    for (item, id) in zip(cases, ids) {
      try setDefault("medium", item.kind)
      requests.clear()
      let hub = try reopen(id)
      runTurn(in: hub)
      XCTAssertEqual(sentEfforts(), item.selected.map { [$0] } ?? [], "\(item)")
      XCTAssertEqual(usedEfforts(in: hub).last, item.selected ?? Self.cliSetting, "\(item)")
    }
  }

  func testReopeningOnAnotherModelUsesItsDefaultOrTheCLISetting() throws {
    for (saved, sent) in [(nil, Self.cliSetting), ("medium", "medium")] {
      let hub = try openConversation(model: Self.large)
      runTurn(in: hub)
      try select("low", in: hub)

      restartApp()
      try setDefault(saved, model: Self.small)
      _ = try reopen(hub.conversationId, launcher: launcher(["--reject-model", Self.large]))

      XCTAssertEqual(sentEfforts(), [sent], "既定: \(saved ?? "未設定")")
    }
  }

  func testModelWithoutEffortReceivesNoRequestAndKeepsTheConversationEffort() throws {
    try setDefault("medium", model: Self.large)
    let hub = try openConversation(launcher: launcher(efforts: Self.onlySmall))
    try select("low", in: hub)
    try switchModel(to: Self.large, in: hub)
    runTurn(in: hub)

    XCTAssertEqual(sentEfforts(), ["low"])
    XCTAssertEqual(usedEfforts(in: hub), [nil])
    XCTAssertEqual(try savedEffort(of: hub), "low")
  }

  private func waitForChildOutcomes(_ count: Int, in hub: HarnessHub) {
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s2") >= count
          && hub.sessionSnapshot(id: "s2")?.isConnected == false
      },
      timeout: Support.timeout, "子の \(count) 回目の完了と休止")
  }
}
