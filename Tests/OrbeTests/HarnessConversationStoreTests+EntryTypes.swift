import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessConversationStoreTests {
  func testAllEntryTypesRoundTripAndDeliveredOmitsPromptText() throws {
    let entries = Self.entriesOfEveryType()
    XCTAssertEqual(Set(entries.map(EntryType.init)), Set(EntryType.allCases), "全種類を保存する")
    let id = UUID().uuidString
    do {
      let store = openStore()
      _ = seedConversation(in: store, id: id, entries: entries)
      store.close()
    }

    do {
      let raw = try rawDatabase()
      let rows = try raw.select(
        "SELECT seq, entry_type, payload_json FROM entries WHERE conversation_id = ? ORDER BY seq ASC",
        [.text(id)]
      ) { (Int($0.int64(at: 0)), $0.text(at: 1) ?? "", $0.text(at: 2) ?? "") }
      XCTAssertEqual(rows.count, entries.count)
      for (index, entry) in entries.enumerated() {
        XCTAssertEqual(rows[index].0, index)
        XCTAssertEqual(rows[index].1, entry.entryType)
      }
      let deliveredJSON = try XCTUnwrap(rows.first { $0.1 == "delivered" }?.2)
      XCTAssertFalse(deliveredJSON.contains("secret-delivered-body"), "利用者の発話の本文は、delivered に残さない")
      let undeliveredJSON = try XCTUnwrap(rows.first { $0.1 == "undelivered" }?.2)
      XCTAssertTrue(
        undeliveredJSON.contains("kept-undelivered-body"), "undelivered は text を保持する")
    }

    let reopened = openStore()
    defer { reopened.close() }
    let loaded = try reopened.loadConversation(id: id)
    XCTAssertEqual(loaded.sessions.first?.entries, entries)
  }

  private static func entriesOfEveryType() -> [HarnessEntry] {
    let diff = HarnessACPToolContent.diff(path: "a.swift", oldText: "old", newText: "new")
    let question = HarnessUserQuestion(
      question: "続行しますか", header: "確認",
      options: [.init(label: "はい", description: "進める")], multiSelect: false
    )
    let delivered = HarnessDeliveredItem(
      from: .init(kind: .human, summary: "s", shown: "hi", text: "secret-delivered-body")
    )
    let undelivered = HarnessDelivery(
      kind: .childDone, summary: "done", shown: "ok", text: "kept-undelivered-body",
      childEntryCount: 3
    )
    return [
      .message(text: "本文"),
      .thought(text: "思考"),
      .tool(
        .init(
          id: "t1", title: "run", kind: "execute", status: .completed, content: [.text("x")],
          output: "out")),
      .toolContent(id: "t1", title: "run", content: [diff]),
      .connected(
        .init(
          resumed: true, acpAgent: "fake", version: "0.1", agent: "worker",
          agentSource: .repository,
          systemPromptDelivery: .antigravityMeta, tools: ["Skill", "Agent"], model: "fake-small"
        )),
      .released(exited: true),
      .delivered(items: [delivered], effort: .desired("medium")),
      .delivered(items: [.init(from: undelivered)], effort: .reported("high")),
      .undelivered(items: [undelivered]),
      .skillAccepted(skill: "review", args: "--fast"),
      .agentStarted(
        .init(
          child: "s2", childKind: .codex, agent: "worker", agentSource: .user,
          skill: "review", group: "g1", model: "fake-large", assigned: true
        )),
      .agentResumed(child: "s2", childKind: .codex, group: "g1"),
      .agentResumed(child: "s2", childKind: .codex, group: nil, childEntryCount: 4),
      .askParentAccepted(question: "方針は？"),
      .askUserAccepted(question: "q1", questions: [question]),
      .userAnswered(question: "q1", answers: ["はい"]),
      .toolRejected(tool: "Agent", error: "不可", reason: .skillUnavailable),
      .autoApproved(title: "Skill"),
      .groupHeld(group: "g1", waitingFor: .turnEnd),
      .groupHeld(group: "g1", waitingFor: .sessions(["s2", "s3"])),
      .groupDelivered(group: "g1", children: ["s2", "s3"]),
      .deadlock(waitingChildren: ["s2", "s3"]),
      .outcome(
        .completed(waits: [.child("s2"), .parent, .user("q1")], reportedTo: "s1", held: false)),
      .outcome(.cancelled(cause: .interrupt)),
      .outcome(.cancelled(cause: .modelSwitchFailed, waits: [.child("s2")])),
      .outcome(.failed(reason: "err", waits: [.child("s2")])),
      .cancelled(cause: .exit, waits: [.user("q1")]),
      .contextPosition(.init(kind: .claude, sessionId: "agent-s1", id: "p1")),
      .rewound(.init(kind: .codex, sessionId: "agent-s2", id: "p2")),
    ] + modelEntries() + approvalPolicyEntries() + [parentHandoffEntry()]
  }

  private static func modelEntries() -> [HarnessEntry] {
    let option = HarnessACPSelectOption(value: "fake-large", name: "Large")
    return [
      .model(
        .init(
          result: .switched, requested: "fake-large", current: "fake-large", options: [option],
          error: nil)),
      .model(
        .init(
          result: .fallback, requested: "retired", current: "fake-large", options: [option],
          error: "fallback")),
      .fallbackExhausted(
        .init(
          mode: .waitingRecovery,
          detail: .init(
            earliestRecoveryAtMs: 1_800_000_000_000,
            candidates: [
              .init(
                kind: .claude, model: "fake-large",
                reason: .quotaExhausted(poolLabel: "5h", resetAtMs: 1_800_000_000_000)),
              .init(kind: .agy, model: nil, reason: .poolReserved),
            ]))),
    ]
  }

  private static func approvalPolicyEntries() -> [HarnessEntry] {
    [
      .approvalPolicy(
        .init(
          result: .switched, policy: .never, requestedMode: "bypassPermissions",
          appliedMode: "bypassPermissions", error: nil)),
      .approvalPolicy(
        .init(
          result: .fallback, policy: .auto, requestedMode: "auto", appliedMode: "acceptEdits",
          error: "fallback")),
      .approvalPolicy(
        .init(
          result: .rejected, policy: .ask, requestedMode: "default", appliedMode: nil,
          error: "rejected")),
    ]
  }
}

private enum EntryType: CaseIterable {
  case message, thought, tool, toolContent, connected, released, delivered, undelivered
  case skillAccepted, agentStarted, agentResumed, askParentAccepted, askUserAccepted
  case userAnswered, toolRejected, autoApproved, groupHeld, groupDelivered, model
  case approvalPolicy, parentHandoff, fallbackExhausted, deadlock, outcome, cancelled
  case contextPosition, rewound

  init(_ entry: HarnessEntry) {
    self =
      switch entry {
      case .message: .message
      case .thought: .thought
      case .tool: .tool
      case .toolContent: .toolContent
      case .connected: .connected
      case .released: .released
      case .delivered: .delivered
      case .undelivered: .undelivered
      case .skillAccepted: .skillAccepted
      case .agentStarted: .agentStarted
      case .agentResumed: .agentResumed
      case .askParentAccepted: .askParentAccepted
      case .askUserAccepted: .askUserAccepted
      case .userAnswered: .userAnswered
      case .toolRejected: .toolRejected
      case .autoApproved: .autoApproved
      case .groupHeld: .groupHeld
      case .groupDelivered: .groupDelivered
      case .model: .model
      case .approvalPolicy: .approvalPolicy
      case .parentHandoff: .parentHandoff
      case .fallbackExhausted: .fallbackExhausted
      case .deadlock: .deadlock
      case .outcome: .outcome
      case .cancelled: .cancelled
      case .contextPosition: .contextPosition
      case .rewound: .rewound
      }
  }
}
