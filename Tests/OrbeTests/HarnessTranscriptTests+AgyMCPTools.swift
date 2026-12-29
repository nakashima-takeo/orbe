import Foundation
import XCTest

@testable import Orbe

extension HarnessTranscriptTests {
  func testAgyCallMCPToolOwnershipAndPermissionRejectFalsePositives() {
    let exposed: Set<String> = ["AskParent", "AskUserQuestion"]
    let server = HarnessMCPServer.serverName
    let validInput: HarnessJSONValue = .object([
      "ServerName": .string(server),
      "ToolName": .string("AskParent"),
      "Arguments": .object(["question": .string("確認")]),
    ])

    let validCall = makeCall(
      id: "1", title: "MCP Tool AskParent", name: "call_mcp_tool", kind: "execute",
      rawInput: validInput)
    XCTAssertTrue(
      HarnessAgentKind.agy.isToolOfServer(validCall, server: server, toolNames: exposed))
    XCTAssertEqual(HarnessAgentKind.agy.resolvedHookToolName(validCall), "call_mcp_tool")

    let request = HarnessACPPermissionRequest(
      sessionId: "s1", toolCall: validCall, options: [], meta: nil)
    XCTAssertTrue(
      HarnessAgentKind.agy.isPermissionOfServer(
        request, merged: validCall, server: server, toolNames: exposed,
        allowUnspecifiedTool: false))

    let missingToolCall = makeCall(
      id: "missing-tool-perm", name: "call_mcp_tool",
      rawInput: .object(["ServerName": .string(server)]))
    let missingToolRequest = HarnessACPPermissionRequest(
      sessionId: "s1", toolCall: missingToolCall, options: [], meta: nil)
    XCTAssertFalse(
      HarnessAgentKind.agy.isPermissionOfServer(
        missingToolRequest, merged: missingToolCall, server: server, toolNames: exposed,
        allowUnspecifiedTool: true))

    let codexUnmatchedCall = makeCall(
      id: "codex-unmatched", rawInput: .object(["serverName": .string(server)]))
    let codexUnmatchedRequest = HarnessACPPermissionRequest(
      sessionId: "s1", toolCall: codexUnmatchedCall, options: [],
      meta: ["is_mcp_tool_approval": .bool(true)])
    XCTAssertFalse(
      HarnessAgentKind.agy.isPermissionOfServer(
        codexUnmatchedRequest, merged: codexUnmatchedCall, server: server, toolNames: exposed,
        allowUnspecifiedTool: true))

    let orbeControlCall = makeCall(
      id: "2", name: "call_mcp_tool",
      rawInput: .object([
        "ServerName": .string("orbecontrol"),
        "ToolName": .string("list_tabs"),
        "Arguments": .object([:]),
      ]))
    XCTAssertFalse(
      HarnessAgentKind.agy.isToolOfServer(
        orbeControlCall, server: server, toolNames: ["list_tabs"]))
    XCTAssertTrue(
      HarnessAgentKind.agy.isToolOfServer(
        orbeControlCall, server: "orbecontrol", toolNames: ["list_tabs"]))

    let invalidCalls = makeInvalidAgyCallMCPToolCases(server: server, validInput: validInput)
    for call in invalidCalls {
      XCTAssertFalse(
        HarnessAgentKind.agy.isToolOfServer(call, server: server, toolNames: exposed),
        call.toolCallId)
    }
  }

  private func makeInvalidAgyCallMCPToolCases(
    server: String, validInput: HarnessJSONValue
  ) -> [HarnessACPToolCallInfo] {
    [
      makeCall(
        id: "unexposed", name: "call_mcp_tool",
        rawInput: .object(["ServerName": .string(server), "ToolName": .string("Skill")])),
      makeCall(
        id: "missing-tool", name: "call_mcp_tool",
        rawInput: .object(["ServerName": .string(server)])),
      makeCall(
        id: "missing-server", name: "call_mcp_tool",
        rawInput: .object(["ToolName": .string("AskParent")])),
      makeCall(
        id: "null-tool", name: "call_mcp_tool",
        rawInput: .object(["ServerName": .string(server), "ToolName": .null])),
      makeCall(
        id: "non-string-tool", name: "call_mcp_tool",
        rawInput: .object(["ServerName": .string(server), "ToolName": .int(1)])),
      makeCall(
        id: "non-string-server", name: "call_mcp_tool",
        rawInput: .object(["ServerName": .bool(true), "ToolName": .string("AskParent")])),
      makeCall(id: "nil-input", name: "call_mcp_tool", rawInput: nil),
      makeCall(id: "array-input", name: "call_mcp_tool", rawInput: .array([.string(server)])),
      makeCall(
        id: "lowercase-input-keys", name: "call_mcp_tool",
        rawInput: .object(["serverName": .string(server), "toolName": .string("AskParent")])),
      makeCall(
        id: "case-mismatch-server", name: "call_mcp_tool",
        rawInput: .object([
          "ServerName": .string(server.uppercased()), "ToolName": .string("AskParent"),
        ])),
      makeCall(
        id: "case-mismatch-tool", name: "call_mcp_tool",
        rawInput: .object(["ServerName": .string(server), "ToolName": .string("askparent")])),
      makeCall(id: "uppercase-call-name", name: "CALL_MCP_TOOL", rawInput: validInput),
      makeCall(
        id: "spoofed-prefixed-call-mcp-tool", name: "call_mcp_tool_extra", rawInput: validInput),
      makeCall(id: "spoofed-read", name: "read_file", rawInput: validInput),
      makeCall(id: "spoofed-nil-name", name: nil, rawInput: validInput),
      makeCall(id: "spoofed-other-prefix", name: "mcp_other_AskParent", rawInput: validInput),
    ]
  }

  func testACPDecodeToolCallInfoNormalizesEmptyStringsWhilePreservingNonEmptyScalars() throws {
    let emptyUpdate: HarnessJSONValue = .object([
      "update": .object([
        "sessionUpdate": .string("tool_call_update"),
        "toolCallId": .string("t1"),
        "title": .string(""),
        "name": .string(""),
        "kind": .string(""),
        "status": .string(""),
      ])
    ])
    guard case .toolCallUpdate(let decodedEmpty)? = HarnessACPDecode.sessionUpdate(emptyUpdate)
    else {
      return XCTFail("tool_call_update のデコードに失敗")
    }
    XCTAssertNil(decodedEmpty.title)
    XCTAssertNil(decodedEmpty.name)
    XCTAssertNil(decodedEmpty.kind)
    XCTAssertNil(decodedEmpty.status)

    let emptyPermission: HarnessJSONValue = .object([
      "sessionId": .string("s1"),
      "toolCall": .object([
        "toolCallId": .string("p1"),
        "title": .string(""),
        "name": .string(""),
        "kind": .string(""),
        "status": .string(""),
      ]),
      "options": .array([]),
    ])
    let decodedPerm = try XCTUnwrap(HarnessACPDecode.permissionRequest(emptyPermission))
    XCTAssertNil(decodedPerm.toolCall.title)
    XCTAssertNil(decodedPerm.toolCall.name)
    XCTAssertNil(decodedPerm.toolCall.kind)
    XCTAssertNil(decodedPerm.toolCall.status)

    let dangerousCall: HarnessJSONValue = .object([
      "update": .object([
        "sessionUpdate": .string("tool_call"),
        "toolCallId": .string("t2"),
        "title": .string("\u{202E}\n"),
        "name": .string(" "),
        "kind": .string("\t"),
        "status": .string(" "),
      ])
    ])
    guard case .toolCall(let decodedScalars)? = HarnessACPDecode.sessionUpdate(dangerousCall)
    else {
      return XCTFail("非空スカラーの tool_call デコードに失敗")
    }
    XCTAssertEqual(decodedScalars.title, "\u{202E}\n")
    XCTAssertEqual(decodedScalars.name, " ")
    XCTAssertEqual(decodedScalars.kind, "\t")
    XCTAssertEqual(decodedScalars.status, .unknown(" "))
    XCTAssertEqual(
      HarnessTranscript.resolvedApprovalTitle(merged: decodedScalars),
      "\\u{202E}\\u{000A}"
    )
  }

  func testMergeToolCallAndTranscriptPreserveFieldsAcrossEmptyUpdatesAndAgyCallMCPTool() throws {
    let rawInput: HarnessJSONValue = .object([
      "ServerName": .string(HarnessMCPServer.serverName),
      "ToolName": .string("ListModels"),
      "Arguments": .object([:]),
    ])
    let first = makeCall(
      id: "lm1", title: "MCP Tool ListModels", name: "call_mcp_tool", kind: "execute",
      status: .inProgress, rawInput: rawInput)
    assertMergeToolCallNormalization(first: first, rawInput: rawInput)

    let excludedTools: Set<String> = ["Skill", "Agent", "AskParent", "AskUserQuestion"]
    let transcript = HarnessTranscript()
    transcript.startTurn()
    transcript.apply(.agentMessageChunk("前半"), kind: .agy, excludedTools: excludedTools)
    transcript.apply(
      .toolCall(makeCall(id: "s1", name: "call_mcp_tool", status: .inProgress)),
      kind: .agy, excludedTools: excludedTools)
    transcript.apply(.agentMessageChunk("後半"), kind: .agy, excludedTools: excludedTools)
    let excludeEffect = transcript.apply(
      .toolCallUpdate(
        makeCall(
          id: "s1", title: "", name: "", kind: "",
          rawInput: .object([
            "ServerName": .string(HarnessMCPServer.serverName),
            "ToolName": .string("Skill"),
          ]))),
      kind: .agy, excludedTools: excludedTools)
    XCTAssertTrue(excludeEffect.pendingChanged)
    XCTAssertTrue(transcript.isHarnessCall("s1"))
    XCTAssertEqual(transcript.pending, [.message(text: "後半")])
    XCTAssertEqual(transcript.finalMessage(), "前半後半")

    transcript.apply(.toolCall(first), kind: .agy, excludedTools: excludedTools)
    let done = transcript.apply(
      .toolCallUpdate(makeCall(id: "lm1", title: "", name: "", kind: "", status: .completed)),
      kind: .agy, excludedTools: excludedTools)
    let completed = try XCTUnwrap(done.completedTools.first)
    XCTAssertEqual(completed.entry.title, "MCP Tool ListModels")
    XCTAssertEqual(completed.entry.kind, "execute")
    XCTAssertEqual(completed.entry.status, .completed)
    XCTAssertTrue(
      HarnessAgentKind.agy.isToolOfServer(
        completed.call, server: HarnessMCPServer.serverName,
        toolNames: HarnessMCPToolRegistry.allToolNames))
  }

  private func assertMergeToolCallNormalization(
    first: HarnessACPToolCallInfo,
    rawInput: HarnessJSONValue
  ) {
    let initialEmpty = HarnessTranscript.mergeToolCall(
      existing: nil,
      incoming: makeCall(id: "e1", title: "", name: "", kind: "", content: [])
    )
    XCTAssertNil(initialEmpty.title)
    XCTAssertNil(initialEmpty.name)
    XCTAssertNil(initialEmpty.kind)
    XCTAssertEqual(initialEmpty.content, [])

    let merged = HarnessTranscript.mergeToolCall(
      existing: first,
      incoming: makeCall(id: "lm1", title: "", name: "", kind: "", status: .completed)
    )
    XCTAssertEqual(merged.title, "MCP Tool ListModels")
    XCTAssertEqual(merged.name, "call_mcp_tool")
    XCTAssertEqual(merged.kind, "execute")
    XCTAssertEqual(merged.status, .completed)
    XCTAssertEqual(merged.rawInput, rawInput)

    let dangerousInitial = HarnessTranscript.mergeToolCall(
      existing: nil,
      incoming: makeCall(id: "d1", title: "\u{202E}\n", name: " ", kind: "\t")
    )
    let dangerousMerged = HarnessTranscript.mergeToolCall(
      existing: dangerousInitial,
      incoming: makeCall(id: "d1", title: "", name: "", kind: "")
    )
    XCTAssertEqual(dangerousMerged.title, "\u{202E}\n")
    XCTAssertEqual(dangerousMerged.name, " ")
    XCTAssertEqual(dangerousMerged.kind, "\t")
    XCTAssertEqual(
      HarnessTranscript.resolvedApprovalTitle(merged: dangerousMerged),
      "\\u{202E}\\u{000A}"
    )
  }
}
