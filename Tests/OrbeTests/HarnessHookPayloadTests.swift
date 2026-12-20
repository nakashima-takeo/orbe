import Foundation
import XCTest

@testable import Orbe

/// 標準入力の上限保護（JSON として有効なまま大きい項目から切り詰める）を守る。
///
/// 壊れると何が起きるか。巨大なツール出力や入力でフックへ壊れた JSON が渡る、または上限を超えた書込でフックが詰まる。
final class HarnessHookPayloadTests: OrbeTestCase {
  private let context = HarnessHookSessionContext(
    conversationId: "C1", sessionId: "s1", cwd: "/tmp", kind: .claude, isRoot: true, role: nil)

  private func object(_ data: Data) throws -> [String: HarnessJSONValue] {
    try XCTUnwrap(HarnessJSONValue.parse(line: data)?.objectValue)
  }

  func testPostToolUseReplacesResultBeforeInput() throws {
    let tool = HarnessHookToolPayload(
      toolUseId: "t1", toolName: "Bash", toolTitle: "ls", toolKind: nil,
      toolInput: .string(String(repeating: "i", count: 300)))
    let notification = HarnessHookNotification.postToolUse(
      tool, status: .completed, result: .string(String(repeating: "r", count: 300)))

    let resultOnly = try object(
      HarnessHookPayload.stdin(for: notification, context: context, maxBytes: 600))
    XCTAssertEqual(
      resultOnly["tool_result"], .object(["truncated": .bool(true), "original_bytes": .int(302)]))
    XCTAssertEqual(resultOnly["tool_input"], tool.toolInput, "結果だけで収まれば入力は残す")

    let data = HarnessHookPayload.stdin(for: notification, context: context, maxBytes: 350)
    XCTAssertLessThanOrEqual(data.count, 350)
    XCTAssertEqual(
      try object(data)["tool_input"],
      .object(["truncated": .bool(true), "original_bytes": .int(302)]))
  }

  func testUserPromptIsCutAtScalarBoundaryWithinLimit() throws {
    let prompt = String(repeating: "あ", count: 200)
    let data = HarnessHookPayload.stdin(
      for: .userPromptSubmit(prompt: prompt, skill: nil), context: context, maxBytes: 300)

    XCTAssertLessThanOrEqual(data.count, 300)
    let decoded = try object(data)
    XCTAssertEqual(decoded["prompt_truncated"], .bool(true))
    let kept = try XCTUnwrap(decoded["prompt"]?.stringValue)
    XCTAssertFalse(kept.isEmpty)
    XCTAssertTrue(prompt.hasPrefix(kept))
  }
}
