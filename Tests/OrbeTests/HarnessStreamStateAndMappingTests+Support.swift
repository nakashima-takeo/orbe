import Foundation
import XCTest

@testable import Orbe

/// 写像テスト群が共有するセッション要約・写像コンテキスト・ログ取り出しの補助。
extension HarnessStreamStateAndMappingTests {
  func makeSummary(
    id: String,
    seq: Int,
    parentId: String?,
    role: String? = nil,
    state: HarnessSessionState = .idle,
    isConnected: Bool = true
  ) -> HarnessStreamSessionSummary {
    HarnessStreamSessionSummary(
      id: id, seq: seq, kind: .claude, parentId: parentId, role: role,
      roleSource: role == nil ? nil : .user, model: "claude-opus-4-6", state: state,
      isConnected: isConnected)
  }

  func makeMapperContext(
    isRoot: Bool = true,
    sessions: [HarnessStreamSessionSummary],
    activeGroups: [HarnessGroupTracker.GroupSnapshot] = [],
    inquiries: [HarnessInquiry] = [],
    waits: [HarnessWait] = []
  ) -> HarnessStreamEntryMapper.Context {
    HarnessStreamEntryMapper.Context(
      isRootSession: isRoot,
      sessionsById: Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) }),
      activeGroups: activeGroups,
      activeInquiries: inquiries,
      sessionWaits: waits,
      markdownBlocks: { PrCommentMarkdown.blocks($0, style: .harnessStream) },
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
