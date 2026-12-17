import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 親ハンドオフ境界でのツール追跡の世代リセットを守る。新 CLI は旧 CLI と同じ `toolCallId` を再利用しうるため、
/// 境界より前の完了済みツールと照合しない。
///
/// 壊れると何が起きるか: 新 CLI のツール実行が旧 CLI のツールの遅延内容として扱われて表示から消える、
/// 再起動後の復元で旧ツールの差分が新ツールの内容で上書きされる。
extension HarnessTranscriptTests {
  /// 実行中から閉じた旧世代のツールと同じ ID は、リセット前は遅延内容、リセット後は新しいツールとして扱う。
  func testResetToolTrackingForHandoffStartsNewToolForReusedId() {
    let transcript = HarnessTranscript()
    transcript.apply(Self.toolCall("call_1", title: "旧ツール"), kind: .claude, exposedTools: [])
    transcript.closeRunning()
    transcript.apply(Self.toolCall("call_1", title: "旧ツール"), kind: .claude, exposedTools: [])
    XCTAssertEqual(
      transcript.committed.last,
      .toolContent(id: "call_1", title: "旧ツール", content: [.text("x")]), "リセット前は遅延内容")

    transcript.resetToolTrackingForHandoff()
    transcript.apply(Self.toolCall("call_1", title: "新ツール"), kind: .codex, exposedTools: [])
    XCTAssertEqual(transcript.pending.count, 1)
    guard case .tool(let tool) = transcript.pending.first else {
      return XCTFail("新しいツールとして実行中に並ぶ")
    }
    XCTAssertEqual(tool.title, "新ツール")
  }

  /// 復元時は最後の境界ログより後の完了済みツールだけを照合対象にする。
  func testRestoredParentHandoffExcludesEarlierToolsFromMatching() {
    let restored = HarnessTranscript(restored: [Self.finishedTool("call_1"), Self.handoffEntry])
    restored.apply(Self.toolCall("call_1", title: "新ツール"), kind: .codex, exposedTools: [])
    XCTAssertEqual(restored.pending.count, 1, "境界より前のツールとは照合しない")

    let withoutBoundary = HarnessTranscript(restored: [Self.finishedTool("call_1")])
    withoutBoundary.apply(Self.toolCall("call_1", title: "遅延"), kind: .claude, exposedTools: [])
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

  /// 未実体化の置換は確定履歴・進行中表示・ツール世代・照合状態をすべて初期状態へ戻す。
  func testResetForUnmaterializedHandoffRestoresInitialState() {
    let transcript = HarnessTranscript()
    transcript.add(.message(text: "旧親の接続記録"))
    transcript.startTurn()
    transcript.apply(Self.toolCall("call_1", title: "実行中"), kind: .claude, exposedTools: [])
    transcript.apply(.agentMessageChunk("発話"), kind: .claude, exposedTools: [])

    transcript.resetForUnmaterializedHandoff()
    XCTAssertEqual(transcript.committed, [])
    XCTAssertEqual(transcript.pending, [])
    XCTAssertEqual(transcript.toolEpoch, 0)
    XCTAssertEqual(transcript.finalMessage(), "")
    transcript.apply(Self.toolCall("call_1", title: "新ツール"), kind: .codex, exposedTools: [])
    XCTAssertEqual(transcript.pending.count, 1)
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
