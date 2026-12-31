import Foundation
import XCTest

@testable import Orbe

extension HarnessStreamStateAndMappingTests {
  func makeSummary(
    id: String,
    seq: Int,
    parentId: String?,
    agent: String? = nil,
    state: HarnessSessionState = .idle
  ) -> HarnessStreamSessionSummary {
    HarnessStreamSessionSummary(
      id: id, seq: seq, kind: .claude, parentId: parentId, agent: agent,
      agentSource: agent == nil ? nil : .user, model: "claude-opus-4-6", state: state)
  }

  func makeMapperContext(
    isRoot: Bool = true,
    sessions: [HarnessStreamSessionSummary],
    activeGroups: [HarnessGroupTracker.GroupSnapshot] = []
  ) -> HarnessStreamEntryMapper.Context {
    HarnessStreamEntryMapper.Context(
      isRootSession: isRoot,
      sessionsById: Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) }),
      activeGroups: activeGroups,
      markdownBlocks: { HarnessMarkdown.blocks($0) },
      diffResult: { HarnessDiffBuilder.build(oldText: $0, newText: $1) }
    )
  }

  func unwrapLog(
    _ item: HarnessStreamItem, file: StaticString = #filePath, line: UInt = #line
  ) throws -> HarnessStreamLogItem {
    guard case .log(let log) = item.kind else {
      XCTFail("ログ項目ではない: \(item.kind)", file: file, line: line)
      throw CancellationError()
    }
    return log
  }
}
