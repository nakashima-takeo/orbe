import Foundation
import XCTest

@testable import Orbe

/// ストリームログの `BodyBlock.diff(..., allowsEditorInspect:)` が適用済み diff
/// （完了済み `.tool` および統合済み遅延 `.toolContent`）でのみ `true` になることを守る（#24）。
extension HarnessStreamStateAndMappingTests {
  /// `.tool(.completed)`（遅延 `.toolContent` 統合含む）のみ `allowsEditorInspect == true`、
  /// 非完了ステータス・`mapPending`・孤立 `.toolContent` はすべて `false` であることを守る。
  func testAppliedDiffAllowsEditorInspectOnlyForCompletedTools() throws {
    let sessions = [makeSummary(id: "s1", seq: 1, parentId: nil, state: .working)]
    let ctx = makeMapperContext(sessions: sessions)
    let sampleDiff = HarnessACPToolContent.diff(path: "a.swift", oldText: "old\n", newText: "new\n")

    try assertCommittedToolStatusesAppliedDiffFlag(sampleDiff: sampleDiff, context: ctx)
    try assertDelayedAndOrphanToolContentAppliedDiffFlag(sampleDiff: sampleDiff, context: ctx)
    try assertPendingToolAppliedDiffFlag(sampleDiff: sampleDiff, context: ctx)
  }

  private func assertCommittedToolStatusesAppliedDiffFlag(
    sampleDiff: HarnessACPToolContent,
    context ctx: HarnessStreamEntryMapper.Context
  ) throws {
    let statuses: [(HarnessToolEntryStatus, Bool)] = [
      (.completed, true),
      (.inProgress, false),
      (.pending, false),
      (.failed, false),
      (.unknown, false),
    ]
    let statusEntries: [HarnessEntry] = statuses.enumerated().map { idx, pair in
      .tool(
        HarnessToolEntry(
          id: "t-\(idx)", title: "edit-\(idx)", kind: "edit", status: pair.0,
          content: [sampleDiff], output: ""))
    }
    let mapped = HarnessStreamEntryMapper.mapCommitted(statusEntries, context: ctx).items
      .flattenedLogs
    for (idx, pair) in statuses.enumerated() {
      let allows = try extractAllowsEditorInspect(from: mapped[idx])
      XCTAssertEqual(
        allows, pair.1, "status == \(pair.0) の allowsEditorInspect は \(pair.1) であるべき")
    }
  }

  private func assertDelayedAndOrphanToolContentAppliedDiffFlag(
    sampleDiff: HarnessACPToolContent,
    context ctx: HarnessStreamEntryMapper.Context
  ) throws {
    let entries: [HarnessEntry] = [
      .tool(
        .init(id: "d-ok", title: "ok", kind: "edit", status: .completed, content: [], output: "")),
      .toolContent(id: "d-ok", title: "ok", content: [sampleDiff]),
      .tool(
        .init(id: "d-fail", title: "fail", kind: "edit", status: .failed, content: [], output: "")),
      .toolContent(id: "d-fail", title: "fail", content: [sampleDiff]),
      .tool(
        .init(
          id: "d-run", title: "run", kind: "edit", status: .inProgress, content: [], output: "")),
      .toolContent(id: "d-run", title: "run", content: [sampleDiff]),
      .toolContent(id: "orphan-1", title: "orphan", content: [sampleDiff]),
    ]
    let items = HarnessStreamEntryMapper.mapCommitted(entries, context: ctx).items.flattenedLogs
    XCTAssertEqual(items.count, 4, "3 件は元 .tool へ統合され、1 件は孤立ステップになる")
    XCTAssertTrue(
      try extractAllowsEditorInspect(from: items[0]),
      "完了済み .tool へ統合された遅延 .toolContent は allowsEditorInspect == true")
    XCTAssertFalse(
      try extractAllowsEditorInspect(from: items[1]),
      "失敗 .tool へ統合された遅延 .toolContent は allowsEditorInspect == false")
    XCTAssertFalse(
      try extractAllowsEditorInspect(from: items[2]),
      "進行中 .tool へ統合された遅延 .toolContent は allowsEditorInspect == false")
    XCTAssertFalse(
      try extractAllowsEditorInspect(from: items[3]),
      "孤立 .toolContent（mapOrphanToolContent）は allowsEditorInspect == false")
  }

  private func assertPendingToolAppliedDiffFlag(
    sampleDiff: HarnessACPToolContent,
    context ctx: HarnessStreamEntryMapper.Context
  ) throws {
    let pendingItems = HarnessStreamEntryMapper.mapPending(
      [
        .tool(
          .init(
            id: "p-run", title: "p1", kind: "edit", status: .inProgress, content: [sampleDiff],
            output: "")),
        .tool(
          .init(
            id: "p-done", title: "p2", kind: "edit", status: .completed, content: [sampleDiff],
            output: "")),
      ],
      context: ctx
    ).composedItems.flattenedLogs
    XCTAssertFalse(
      try extractAllowsEditorInspect(from: pendingItems[0]),
      "pending 進行中ツールは allowsEditorInspect == false")
    XCTAssertFalse(
      try extractAllowsEditorInspect(from: pendingItems[1]),
      "pending 経路では status == .completed でも allowsEditorInspect == false")
  }

  private func extractAllowsEditorInspect(from log: HarnessStreamLogItem) throws -> Bool {
    let allows: Bool? =
      if case .diff(_, _, let flag)? = log.bodyBlocks.first { flag } else { nil }
    return try XCTUnwrap(allows, "先頭ブロックが .diff ではない: \(log.bodyBlocks)")
  }
}
