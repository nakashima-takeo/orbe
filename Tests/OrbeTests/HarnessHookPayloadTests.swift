import Foundation
import XCTest

@testable import Orbe

final class HarnessHookPayloadTests: OrbeTestCase {
  private let context = HarnessHookSessionContext(
    conversationId: "C1", sessionId: "s1", cwd: "/tmp", kind: .claude, isRoot: true, agent: nil)

  private func object(_ data: Data) throws -> [String: HarnessJSONValue] {
    try XCTUnwrap(HarnessJSONValue.parse(line: data)?.objectValue)
  }

  private let tool = HarnessHookToolPayload(
    toolUseId: "t1", toolName: "Bash", toolTitle: "ls", toolKind: nil,
    toolInput: .string(String(repeating: "i", count: 300)))

  private func postToolUse(raw: HarnessJSONValue?, output: String?) -> HarnessHookNotification {
    .postToolUse(tool, status: .completed, result: HarnessHookToolResult(raw: raw, output: output))
  }

  func testPostToolUsePassesRawResultAndOutputAndOmitsEmptyOutput() throws {
    let both = try object(
      HarnessHookPayload.stdin(
        for: postToolUse(raw: .object(["exit_code": .int(0)]), output: "body\nlog"),
        context: context))
    XCTAssertEqual(both["tool_result"], .object(["exit_code": .int(0)]))
    XCTAssertEqual(both["tool_output"], .string("body\nlog"))
    XCTAssertNil(both["tool_output_truncated"])

    let neither = try object(
      HarnessHookPayload.stdin(for: postToolUse(raw: nil, output: nil), context: context))
    XCTAssertEqual(neither["tool_result"], .null)
    XCTAssertNil(neither["tool_output"])
  }

  func testPostToolUseCutsOutputThenReplacesResultThenInput() throws {
    let output = String(repeating: "あ", count: 200)
    let notification = postToolUse(
      raw: .string(String(repeating: "r", count: 300)), output: output)
    let full = HarnessHookPayload.stdin(for: notification, context: context, maxBytes: .max).count
    let replaced = HarnessJSONValue.object(["truncated": .bool(true), "original_bytes": .int(302)])

    let cutData = HarnessHookPayload.stdin(
      for: notification, context: context, maxBytes: full - 100)
    XCTAssertLessThanOrEqual(cutData.count, full - 100)
    let cut = try object(cutData)
    XCTAssertEqual(cut["tool_output_truncated"], .bool(true))
    let kept = try XCTUnwrap(cut["tool_output"]?.stringValue)
    XCTAssertFalse(kept.isEmpty)
    XCTAssertTrue(output.hasPrefix(kept))
    XCTAssertEqual(cut["tool_result"], .string(String(repeating: "r", count: 300)))
    XCTAssertEqual(cut["tool_input"], tool.toolInput)

    let resultData = HarnessHookPayload.stdin(
      for: notification, context: context, maxBytes: full - 650)
    XCTAssertLessThanOrEqual(resultData.count, full - 650)
    let resultOnly = try object(resultData)
    XCTAssertEqual(resultOnly["tool_output"], .string(""))
    XCTAssertEqual(resultOnly["tool_result"], replaced)
    XCTAssertEqual(resultOnly["tool_input"], tool.toolInput, "結果の置換で収まれば入力は残す")

    let inputData = HarnessHookPayload.stdin(
      for: notification, context: context, maxBytes: full - 900)
    XCTAssertLessThanOrEqual(inputData.count, full - 900)
    XCTAssertEqual(try object(inputData)["tool_input"], replaced)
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
