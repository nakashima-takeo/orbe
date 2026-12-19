import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 親ハンドオフ境界でのツール追跡の世代リセットと、回復待ちの全候補枯渇ログでの最終発言の区切りを守る。新 CLI は
/// 旧 CLI と同じ `toolCallId` を再利用しうるため、境界より前の完了済みツールと照合しない。
///
/// 壊れると何が起きるか: 新 CLI のツール実行が旧 CLI のツールの遅延内容として扱われて表示から消える、
/// 再起動後の復元で旧ツールの差分が新ツールの内容で上書きされる、回復待ちの前後の応答が 1 つの報告に連結される。
extension HarnessTranscriptTests {
  /// 回復待ちの全候補枯渇ログは世代を進め、回復後に続けた発話だけを最終発言にする。即停止のログは世代を進めない。
  func testRecoveryWaitLogAdvancesToolEpochButStopLogDoesNot() {
    let detail = HarnessFallbackExhaustedDetail(candidates: [
      HarnessFallbackExhaustedCandidate(
        kind: .claude, model: nil, reason: .quotaExhausted(poolLabel: nil, resetAtMs: nil))
    ])
    let resumed = HarnessTranscript()
    resumed.startTurn()
    resumed.apply(.agentMessageChunk("待機前の途中応答"), kind: .claude, excludedTools: [])
    resumed.add(.fallbackExhausted(.init(mode: .waitingRecovery, detail: detail)))
    resumed.apply(.agentMessageChunk("再開後の応答"), kind: .claude, excludedTools: [])
    XCTAssertEqual(resumed.finalMessage(), "再開後の応答")

    let stopped = HarnessTranscript()
    stopped.startTurn()
    stopped.apply(.agentMessageChunk("完了した応答"), kind: .claude, excludedTools: [])
    stopped.add(.fallbackExhausted(.init(mode: .stopped, detail: detail)))
    XCTAssertEqual(stopped.finalMessage(), "完了した応答")
  }

  /// 復元時は最後の境界ログより後の完了済みツールだけを照合対象にする。
  func testRestoredParentHandoffExcludesEarlierToolsFromMatching() {
    let restored = HarnessTranscript(restored: [Self.finishedTool("call_1"), Self.handoffEntry])
    restored.apply(Self.toolCall("call_1", title: "新ツール"), kind: .codex, excludedTools: [])
    XCTAssertEqual(restored.pending.count, 1, "境界より前のツールとは照合しない")

    let withoutBoundary = HarnessTranscript(restored: [Self.finishedTool("call_1")])
    withoutBoundary.apply(Self.toolCall("call_1", title: "遅延"), kind: .claude, excludedTools: [])
    XCTAssertTrue(withoutBoundary.pending.isEmpty)
    XCTAssertEqual(
      withoutBoundary.committed.last, .toolContent(id: "call_1", title: "遅延", content: [.text("x")])
    )
  }

  /// `applyToolContents` は境界ログをまたいで遅延内容を元のツールへ適用しない。
  func testApplyToolContentsDoesNotMergeAcrossParentHandoff() {
    let late = HarnessEntry.toolContent(id: "call_1", title: "t", content: [.text("late")])
    var merged = Self.finishedTool("call_1")
    if case .tool(var tool) = merged {
      tool.content = [.text("late")]
      merged = .tool(tool)
    }
    XCTAssertEqual(
      HarnessTranscript.applyToolContents([Self.finishedTool("call_1"), late]), [merged])
    XCTAssertEqual(
      HarnessTranscript.applyToolContents([Self.finishedTool("call_1"), Self.handoffEntry, late]),
      [Self.finishedTool("call_1"), Self.handoffEntry, late])
  }

  private static let handoffEntry = HarnessEntry.parentHandoff(
    .init(
      fromKind: .claude, fromModel: nil, toKind: .codex, toModel: nil, recentTurnCount: 0,
      changedFiles: [], totalChangedFileCount: 0, resumableChildren: [],
      totalResumableChildCount: 0))

  private static func finishedTool(_ id: String) -> HarnessEntry {
    .tool(
      .init(
        id: id, title: "旧ツール", kind: "execute", status: .completed, content: [], output: ""))
  }

  private static func toolCall(_ id: String, title: String) -> HarnessACPSessionUpdate {
    .toolCall(
      HarnessACPToolCallInfo(
        toolCallId: id, title: title, name: nil, kind: "execute", status: .inProgress,
        content: [.text("x")], rawInput: nil, meta: nil))
  }
}
