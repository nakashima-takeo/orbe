import Foundation
import XCTest

@testable import Orbe

/// ストリームログの `BodyBlock.diff(..., source:)` が適用済み diff
/// （完了済み `.tool` および統合済み遅延 `.toolContent`）でのみ原本を持つことを守る（#24）。
extension HarnessStreamStateAndMappingTests {
  /// `.tool(.completed)`（遅延 `.toolContent` 統合含む）のみ原本を持ち、
  /// 非完了ステータス・`mapPending`・孤立 `.toolContent` はすべて持たないことを守る。
  func testDiffCarriesSourceOnlyForCompletedTools() {
    let sessions = [makeSummary(id: "s1", seq: 1, parentId: nil, state: .working)]
    let ctx = makeMapperContext(sessions: sessions)
    let sampleDiff = HarnessACPToolContent.diff(
      path: "dir/a\tb.swift", oldText: "old\n", newText: "new\n")

    assertCommittedToolStatusesDiffSource(sampleDiff: sampleDiff, context: ctx)
    assertDelayedAndOrphanToolContentDiffSource(sampleDiff: sampleDiff, context: ctx)
    assertPendingToolDiffSource(sampleDiff: sampleDiff, context: ctx)
  }

  private func assertCommittedToolStatusesDiffSource(
    sampleDiff: HarnessACPToolContent,
    context ctx: HarnessStreamEntryMapper.Context
  ) {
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
      let hasSource = hasDiffSource(from: mapped[idx])
      XCTAssertEqual(
        hasSource, pair.1, "status == \(pair.0) の原本の有無は \(pair.1) であるべき")
    }
  }

  private func assertDelayedAndOrphanToolContentDiffSource(
    sampleDiff: HarnessACPToolContent,
    context ctx: HarnessStreamEntryMapper.Context
  ) {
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
      hasDiffSource(from: items[0]),
      "完了済み .tool へ統合された遅延 .toolContent は原本を持つ")
    XCTAssertFalse(
      hasDiffSource(from: items[1]),
      "失敗 .tool へ統合された遅延 .toolContent は原本を持たない")
    XCTAssertFalse(
      hasDiffSource(from: items[2]),
      "進行中 .tool へ統合された遅延 .toolContent は原本を持たない")
    XCTAssertFalse(
      hasDiffSource(from: items[3]),
      "孤立 .toolContent（mapOrphanToolContent）は原本を持たない")
  }

  private func assertPendingToolDiffSource(
    sampleDiff: HarnessACPToolContent,
    context ctx: HarnessStreamEntryMapper.Context
  ) {
    let pendingProjection = HarnessStreamEntryMapper.mapPending(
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
      markdownBlocks: ctx.markdownBlocks
    )
    XCTAssertTrue(
      pendingProjection.composedItems.isEmpty,
      "進行中ツールはストリームアイテムへ写像されず進行中 1 行へ一本化されるため未確定 diff 検査口を生じない")
  }

  private func hasDiffSource(from log: HarnessStreamLogItem) -> Bool {
    guard case .diff(_, _, let source)? = log.bodyBlocks.first else {
      XCTFail("先頭ブロックが .diff ではない: \(log.bodyBlocks)")
      return false
    }
    if let source {
      XCTAssertEqual(source, HarnessDiffSource(path: "dir/a\tb.swift", newText: "new\n"))
    }
    return source != nil
  }
}
