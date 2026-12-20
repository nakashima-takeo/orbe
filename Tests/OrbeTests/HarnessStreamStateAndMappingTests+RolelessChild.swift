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
}
