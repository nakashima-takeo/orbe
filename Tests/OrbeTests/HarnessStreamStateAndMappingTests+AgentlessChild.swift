import Foundation
import XCTest

@testable import Orbe

extension HarnessStreamStateAndMappingTests {
  private func summary(
    id: String, kind: HarnessAgentKind, agent: String?, model: String?, effort: String? = nil
  ) -> HarnessStreamSessionSummary {
    HarnessStreamSessionSummary(
      id: id, seq: Int(id.dropFirst()) ?? 0, kind: kind, parentId: "s1", agent: agent,
      agentSource: agent == nil ? nil : .user, model: model, effort: effort, state: .idle)
  }

  private func detailLines(_ log: HarnessStreamLogItem) -> [HarnessDisplayText] {
    log.bodyBlocks.compactMap {
      if case .detailLine(let text) = $0 { return text }
      return nil
    }
  }

  func testAgentlessSpecifiedChildLogShowsSessionIdModelPairAndAssignment() throws {
    let context = makeMapperContext(
      sessions: [summary(id: "s3", kind: .codex, agent: nil, model: "gpt-5.4")])
    let entry = HarnessEntry.agentStarted(
      .init(
        child: "s3", childKind: .codex, agent: nil, agentSource: nil, skill: nil, group: nil,
        model: "gpt-5.4", assigned: true, explicitlySpecified: true))

    let log = try XCTUnwrap(
      HarnessStreamEntryMapper.mapCommitted([entry], context: context).items.flattenedLogs.first)

    XCTAssertEqual(log.main, .raw("s3"))
    XCTAssertEqual(log.verb, .key(.harnessLogVerbDelegate))
    XCTAssertEqual(log.modelPair, .modelPair(kind: .codex, model: "gpt-5.4"))
    XCTAssertEqual(
      detailLines(log).first,
      .formatKey(.harnessLogDetailAssignment, .harnessLogDetailAssignmentSoftExplicit),
      "エージェントの層の行を持たず、割り当ての行から始まる")
  }

  func testAssignmentDetailDistinguishesHowTheLaunchTargetWasChosen() {
    func detail(_ assigned: Bool, _ specified: Bool, _ disabled: Bool) -> HarnessDisplayText {
      HarnessStreamEntryMapper.assignmentDetail(
        assigned: assigned, explicitlySpecified: specified, autoFallbackDisabled: disabled)
    }
    let expected: [(HarnessDisplayText, L10nKey)] = [
      (detail(true, false, false), .harnessLogDetailAssignmentAssigned),
      (detail(true, true, false), .harnessLogDetailAssignmentSoftExplicit),
      (detail(true, false, true), .harnessLogDetailAssignmentExplicit),
      (detail(false, false, false), .harnessLogDetailAssignmentInherited),
    ]
    for (text, key) in expected {
      XCTAssertEqual(text, .formatKey(.harnessLogDetailAssignment, key))
    }
  }

  func testChildLogDoesNotPairHandedOffModelWithRecordedCli() throws {
    let context = makeMapperContext(
      sessions: [summary(id: "s2", kind: .codex, agent: "implementer", model: "gpt-5.4")])
    let started = HarnessEntry.agentStarted(
      .init(
        child: "s2", childKind: .claude, agent: "implementer", agentSource: .user, skill: nil,
        group: nil, model: nil, assigned: false))
    let resumed = HarnessEntry.agentResumed(child: "s2", childKind: .claude, group: nil)

    let logs = HarnessStreamEntryMapper.mapCommitted([started, resumed], context: context).items
      .flattenedLogs
    XCTAssertEqual(logs.count, 2)
    for log in logs {
      XCTAssertEqual(log.main, .raw("implementer"))
      XCTAssertEqual(log.modelPair, .modelPair(kind: .claude, model: nil))
      XCTAssertTrue(
        detailLines(log).contains(.formatString(.harnessLogDetailModel, "claude")),
        "モデル未記録・別 CLI 引き継ぎ済みの展開詳細は記録時 CLI 名だけを示す")
      XCTAssertFalse(
        detailLines(log).contains {
          if case .formatString(.harnessLogDetailModel, let value) = $0 {
            return value.contains("gpt-5.4")
          }
          return false
        })
    }
  }

  func testDelegationDetailShowsEffortOnlyForTheModelTheChildStillUses() {
    let context = makeMapperContext(
      sessions: [summary(id: "s2", kind: .codex, agent: nil, model: "gpt-5.4", effort: "high")])
    func started(_ kind: HarnessAgentKind, _ model: String) -> HarnessEntry {
      .agentStarted(
        .init(
          child: "s2", childKind: kind, agent: nil, agentSource: nil, skill: nil, group: nil,
          model: model, assigned: true))
    }
    let entries = [
      started(.codex, "gpt-5.4"), started(.codex, "gpt-5.2"), started(.claude, "gpt-5.4"),
    ]

    let logs = HarnessStreamEntryMapper.mapCommitted(entries, context: context).items.flattenedLogs

    XCTAssertEqual(
      logs.map { detailLines($0).last },
      ["gpt-5.4 (codex) · high", "gpt-5.2 (codex)", "gpt-5.4 (claude)"].map {
        .formatString(.harnessLogDetailModel, $0)
      })
  }

  func testDelegationExpandedModelPairAndAgentlessReportQuestionDelegatedAgents() throws {
    let context = makeMapperContext(
      sessions: [
        summary(id: "s2", kind: .claude, agent: "plan", model: "claude-opus-4-6"),
        summary(id: "s3", kind: .codex, agent: nil, model: "codex-gpt-5.4"),
      ])

    let started = HarnessEntry.agentStarted(
      .init(
        child: "s2", childKind: .claude, agent: "plan", agentSource: .user, skill: nil, group: nil,
        model: "claude-opus-4-6", assigned: true))
    let resumed = HarnessEntry.agentResumed(child: "s3", childKind: .codex, group: nil)
    let logs = HarnessStreamEntryMapper.mapCommitted([started, resumed], context: context).items
      .flattenedLogs
    XCTAssertEqual(logs[0].modelPair?.shortDisplayLabel, "opus-4-6")
    XCTAssertTrue(
      detailLines(logs[0]).contains(.formatString(.harnessLogDetailModel, "opus-4-6 (claude)")),
      "agentStarted 展開詳細は <CLI>- 接頭辞除去済みの `<モデル> (<CLI>)` を示す")
    XCTAssertEqual(logs[1].modelPair?.shortDisplayLabel, "gpt-5.4")
    XCTAssertTrue(
      detailLines(logs[1]).contains(.formatString(.harnessLogDetailModel, "gpt-5.4 (codex)")),
      "agentResumed 展開詳細も `<モデル> (<CLI>)` を示す")

    let orphanItems = HarnessStreamEntryMapper.mapCommitted(
      [.agentResumed(child: "s9", childKind: .agy, group: nil)], context: context
    ).items
    let orphanGroup = try unwrapWorkGroup(orphanItems.first)
    let orphanLog = try XCTUnwrap(orphanGroup.steps.first?.log)
    XCTAssertNil(orphanLog.openSessionId)
    XCTAssertEqual(orphanLog.modelPair?.shortDisplayLabel, "agy")
    XCTAssertTrue(detailLines(orphanLog).contains(.formatString(.harnessLogDetailModel, "agy")))
    XCTAssertTrue(orphanGroup.isExpandable, "孤立単一 agentResumed でもモデル行を持つため展開可能")
    XCTAssertFalse(orphanGroup.usesSingleStepDirectBody, "モデル名を持つためステップ行を経由する")

    let reportGroup = try unwrapWorkGroup(
      HarnessStreamEntryMapper.mapCommitted(
        [.delivered(items: [.init(kind: .childDone, summary: "s3 完了", shown: "完了報告")])],
        context: context
      ).items.first)
    XCTAssertEqual(reportGroup.delegatedAgents, ["s3"])

    let questionGroup = try unwrapWorkGroup(
      HarnessStreamEntryMapper.mapCommitted(
        [.delivered(items: [.init(kind: .childQuestion, summary: "s3 質問", shown: "確認")])],
        context: context
      ).items.first)
    XCTAssertEqual(questionGroup.delegatedAgents, ["s3"])
  }
}
