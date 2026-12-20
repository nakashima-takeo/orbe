import Foundation
import XCTest

@testable import Orbe

/// 役割なしの子・明示指定の子・別の CLI へ引き継いだ子の起動ログの写像を守る。
///
/// 壊れると何が起きるか: 役割なしの子の行が空の役割名や余分な空白を含む、明示指定の子が優先順の割り当てと
/// 区別できない、引き継ぎ後のモデルを記録時の CLI と組んで存在しない組み合わせを表示する。
extension HarnessStreamStateAndMappingTests {
  private func summary(
    id: String, kind: HarnessAgentKind, role: String?, model: String?
  ) -> HarnessStreamSessionSummary {
    HarnessStreamSessionSummary(
      id: id, seq: Int(id.dropFirst()) ?? 0, kind: kind, parentId: "s1", role: role,
      roleSource: role == nil ? nil : .user, model: model, state: .idle, isConnected: true)
  }

  private func detailLines(_ log: HarnessStreamLogItem) -> [HarnessDisplayText] {
    log.bodyBlocks.compactMap {
      if case .detailLine(let text) = $0 { return text }
      return nil
    }
  }

  func testRolelessExplicitChildLogShowsSessionIdModelPairAndExplicitAssignment() throws {
    let context = makeMapperContext(
      sessions: [summary(id: "s3", kind: .codex, role: nil, model: "gpt-5.4")])
    let entry = HarnessEntry.agentStarted(
      .init(
        child: "s3", childKind: .codex, role: nil, roleSource: nil, skill: nil, group: nil,
        model: "gpt-5.4", assigned: true, autoFallbackDisabled: true))

    let log = try XCTUnwrap(
      HarnessStreamEntryMapper.mapCommitted([entry], context: context).items.flattenedLogs.first)

    XCTAssertEqual(log.main, .raw("s3"))
    XCTAssertEqual(log.verb, .key(.harnessLogVerbDelegate))
    XCTAssertEqual(log.modelPair, .modelPair(kind: .codex, model: "gpt-5.4"))
    XCTAssertEqual(
      detailLines(log).first,
      .formatKey(.harnessLogDetailAssignment, .harnessLogDetailAssignmentExplicit),
      "役割の層の行を持たず、割り当ての行から始まる")
  }

  func testChildLogDoesNotPairHandedOffModelWithRecordedCli() throws {
    let context = makeMapperContext(
      sessions: [summary(id: "s2", kind: .codex, role: "implementer", model: "gpt-5.4")])
    let started = HarnessEntry.agentStarted(
      .init(
        child: "s2", childKind: .claude, role: "implementer", roleSource: .user, skill: nil,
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

  /// 子委譲・継続ステップの展開詳細モデル行が `<モデル> (<CLI>)`（`<CLI>-` 接頭辞除去済み・未設定時は CLI 名）に
  /// 統一されること、孤立した単一 `.agentResumed` でも展開可能でステップ行を経由すること、および
  /// 役割なし子の `.childDone` / `.childQuestion` が `delegatedRoles` へ子 ID をフォールバックすることを守る。
  func testDelegationExpandedModelPairAndRolelessReportQuestionDelegatedRoles() throws {
    let context = makeMapperContext(
      sessions: [
        summary(id: "s2", kind: .claude, role: "plan", model: "claude-opus-4-6"),
        summary(id: "s3", kind: .codex, role: nil, model: "codex-gpt-5.4"),
      ])

    // 1. agentStarted / agentResumed の 1 行目短縮モデル名と展開詳細 `<モデル> (<CLI>)`。
    let started = HarnessEntry.agentStarted(
      .init(
        child: "s2", childKind: .claude, role: "plan", roleSource: .user, skill: nil, group: nil,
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

    // 2. 孤立した単一 .agentResumed（未知子・モデル未設定）でも展開可能かつステップ行経由になる。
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

    // 3. 役割なし子（s3）の .childDone / .childQuestion は delegatedRoles へ子 ID をフォールバックする。
    let reportGroup = try unwrapWorkGroup(
      HarnessStreamEntryMapper.mapCommitted(
        [.delivered(items: [.init(kind: .childDone, summary: "s3 完了", shown: "完了報告")])],
        context: context
      ).items.first)
    XCTAssertEqual(reportGroup.delegatedRoles, ["s3"])

    let questionGroup = try unwrapWorkGroup(
      HarnessStreamEntryMapper.mapCommitted(
        [.delivered(items: [.init(kind: .childQuestion, summary: "s3 質問", shown: "確認")])],
        context: context
      ).items.first)
    XCTAssertEqual(questionGroup.delegatedRoles, ["s3"])
  }
}
