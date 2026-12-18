import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessTranscript`・`HarnessTextSanitizer`・`HarnessInquiryQueue` の純ロジック境界
/// （`toolEpoch` と最終発言抽出、遅延 `tool-content` 統合、3 CLI ツール補完・後発自前ツール除外、
/// 制御文字/Bidi/ANSI 無害化、問い合わせ回答の除去前検証とキャンセル競合防止）を守る。
///
/// 壊れると何が起きるか: 子の途中経過発言が最終報告に混ざる・消える、完了後の遅延差分が欠落する、
/// 後発更新で自前ツールと判明した項目が実行中一覧にゴミ残りする、Bidi/ANSI で表示が壊れるか
/// コード差分が改変される、または誤回答・キャンセル競合で問い合わせ待ちが永久ハングする。
@MainActor
final class HarnessTranscriptTests: OrbeTestCase {
  private static let allExposedTools: Set<String> = [
    "Skill", "Agent", "AskParent", "AskUserQuestion",
  ]

  private static let nonAdvancingEntries: [HarnessEntry] = [
    .autoApproved(title: "Skill"),
    .groupHeld(group: "g", waitingFor: .turnEnd),
    .groupDelivered(group: "g", children: ["s2"]),
    .model(.init(result: .listed, requested: nil, current: nil, options: [], error: nil)),
    .approvalPolicy(
      .init(
        result: .switched, policy: .never, requestedMode: "bypassPermissions",
        appliedMode: "bypassPermissions", error: nil)),
    .approvalPolicy(
      .init(
        result: .fallback, policy: .auto, requestedMode: "auto", appliedMode: "acceptEdits",
        error: "fallback")),
    .approvalPolicy(
      .init(
        result: .rejected, policy: .ask, requestedMode: "default", appliedMode: nil,
        error: "rejected")),
    .userAnswered(question: "q1", answers: ["yes"]),
    .deadlock(waitingChildren: ["s2"]),
  ]

  /// 世代更新契機（ターン開始・非自前ツール開始・6 種のツール受付/拒否）と非更新契機
  /// （思考・ツール完了・遅延差分・自動許可・組通知・モデル・回答）に従い最終発言を抽出し、
  /// 遅延 `.toolContent` では進行中発話を閉じない。
  func testToolEpochAndFinalMessageBoundaries() {
    let transcript = HarnessTranscript()
    transcript.startTurn()
    transcript.apply(.agentMessageChunk("前段発言"), kind: .claude, excludedTools: Self.allExposedTools)
    transcript.apply(
      .toolCall(makeCall(id: "t1", title: "build", status: .inProgress)),
      kind: .claude,
      excludedTools: Self.allExposedTools
    )
    XCTAssertEqual(transcript.finalMessage(), "", "非自前ツール開始で世代が進む")

    // 非更新契機を挟んでも同一世代の通常発言は連結される。
    transcript.apply(
      .agentMessageChunk("  前半 "), kind: .claude, excludedTools: Self.allExposedTools)
    transcript.apply(.agentThoughtChunk("思考"), kind: .claude, excludedTools: Self.allExposedTools)
    transcript.apply(
      .toolCallUpdate(makeCall(id: "t1", status: .completed)),
      kind: .claude,
      excludedTools: Self.allExposedTools
    )
    for nonAdvancing in Self.nonAdvancingEntries {
      transcript.add(nonAdvancing)
    }
    transcript.apply(.agentMessageChunk("後半"), kind: .claude, excludedTools: Self.allExposedTools)

    // 完了済みツールへの遅延 tool-content では進行中発話を確定しない。
    transcript.apply(
      .toolCallUpdate(makeCall(id: "t1", content: [.text("delayed")])),
      kind: .claude,
      excludedTools: Self.allExposedTools
    )
    XCTAssertEqual(transcript.pending, [.message(text: "後半")])
    XCTAssertEqual(transcript.finalMessage(), "前半 後半")

    // 6 種のツール受付/拒否エントリはいずれも世代を進める。
    let advancing: [HarnessEntry] = [
      .skillAccepted(skill: "s", args: nil),
      .agentStarted(
        .init(
          child: "s2", childKind: .claude, role: "w", roleSource: .user,
          skill: nil, group: nil, model: nil, assigned: false
        )),
      .agentResumed(child: "s2", childKind: .claude, group: nil),
      .askParentAccepted(question: "q"),
      .askUserAccepted(question: "q1", questions: []),
      .toolRejected(tool: "Agent", error: "err", reason: nil),
    ]
    for entry in advancing {
      transcript.apply(.agentMessageChunk("旧"), kind: .claude, excludedTools: Self.allExposedTools)
      transcript.add(entry)
      XCTAssertEqual(transcript.finalMessage(), "", "\(entry.entryType) は世代を進める")
    }
    transcript.apply(
      .agentMessageChunk("  最終\n"), kind: .claude, excludedTools: Self.allExposedTools)
    transcript.endTurn(closeRunningTools: false)
    XCTAssertEqual(transcript.finalMessage(), "最終")
  }

  /// 完了済みツールへの後続更新は非空 `content` のみ `.toolContent` として追記され（復元後も維持）、
  /// `applyToolContents` が元 `.tool` を後勝ち置換しつつ孤立 `.toolContent` を残す。
  func testDelayedToolContentAppendsAndApplyToolContentsMergesLastWriteWins() {
    let initial = HarnessToolEntry(
      id: "t1", title: "edit", kind: "edit", status: .completed,
      content: [.diff(path: "a.swift", oldText: nil, newText: "v1")], output: ""
    )
    let transcript = HarnessTranscript(restored: [.tool(initial)])

    let emptyEffect = transcript.apply(
      .toolCallUpdate(makeCall(id: "t1", content: [])),
      kind: .claude,
      excludedTools: Self.allExposedTools
    )
    XCTAssertTrue(emptyEffect.appended.isEmpty, "空 content の遅延更新は無視する")

    let d1 = HarnessACPToolContent.diff(path: "a.swift", oldText: "v0", newText: "v1")
    let d2 = HarnessACPToolContent.diff(path: "a.swift", oldText: "v0", newText: "v2")
    transcript.apply(
      .toolCallUpdate(makeCall(id: "t1", content: [d1])),
      kind: .claude,
      excludedTools: Self.allExposedTools
    )
    transcript.apply(
      .toolCallUpdate(makeCall(id: "t1", content: [d2])),
      kind: .claude,
      excludedTools: Self.allExposedTools
    )
    transcript.add(.toolContent(id: "orphan", title: "missing", content: [.text("keep")]))

    // 元 .tool は上書きせず追記専用を保つ。
    if case .tool(let original) = transcript.committed[0] {
      XCTAssertEqual(original.content, initial.content)
    } else {
      return XCTFail("先頭が .tool ではない")
    }

    let merged = HarnessTranscript.applyToolContents(transcript.committed)
    XCTAssertEqual(merged.count, 2)
    if case .tool(let updated) = merged[0] {
      XCTAssertEqual(updated.content, [d2])
    } else {
      return XCTFail("統合後先頭が .tool ではない")
    }
    XCTAssertEqual(
      merged[1], .toolContent(id: "orphan", title: "missing", content: [.text("keep")]))
  }

  private struct LateSelfToolCase {
    let kind: HarnessAgentKind
    let first: HarnessACPToolCallInfo
    let second: HarnessACPToolCallInfo
  }

  /// 3 CLI（`claude` / `codex` / `agy`）で 2 回目以降の更新により自前 `orbeharness` ツールと判明した場合は
  /// 実行中一覧から除去し、`codex` の追加端末出力は ANSI/CR 無害化付きで二重追記せず連結する。
  func testThreeCliToolMergeLateSelfToolRemovalAndCodexExtraOutput() {
    let cases: [LateSelfToolCase] = [
      .init(
        kind: .claude,
        first: makeCall(
          id: "c1", status: .inProgress, meta: ["claudeCode": .object(["other": .bool(true)])]),
        second: makeCall(
          id: "c1", meta: ["claudeCode": .object(["toolName": .string("mcp__orbeharness__Skill")])])
      ),
      .init(
        kind: .codex,
        first: makeCall(id: "c2", status: .pending),
        second: makeCall(
          id: "c2",
          rawInput: .object(["server": .string("orbeharness"), "tool": .string("Skill")])
        )
      ),
      .init(
        kind: .agy,
        first: makeCall(id: "c3", status: .pending),
        second: makeCall(id: "c3", name: "mcp_orbeharness_Agent")
      ),
    ]
    for item in cases {
      let transcript = HarnessTranscript()
      transcript.apply(.toolCall(item.first), kind: item.kind, excludedTools: Self.allExposedTools)
      XCTAssertEqual(transcript.pending.count, 1, "\(item.kind): 初回は実行中へ入る")
      let effect = transcript.apply(
        .toolCallUpdate(item.second), kind: item.kind, excludedTools: Self.allExposedTools)
      XCTAssertTrue(effect.pendingChanged, "\(item.kind): 除外時に pendingChanged を通知する")
      XCTAssertTrue(transcript.pending.isEmpty, "\(item.kind): 自前ツール判明後に実行中から除去する")
      XCTAssertTrue(transcript.isHarnessCall(item.first.toolCallId))
    }

    let codex = HarnessTranscript()
    codex.apply(
      .toolCall(
        makeCall(
          id: "run1", title: "test", status: .inProgress,
          meta: ["terminal_output_delta": .object(["data": .string("\u{1B}[32mok\u{1B}[0m\r\n")])]
        )),
      kind: .codex,
      excludedTools: Self.allExposedTools
    )
    codex.apply(
      .toolCallUpdate(
        makeCall(
          id: "run1",
          meta: ["terminal_output_delta": .object(["data": .string("prog\rdone")])]
        )),
      kind: .codex,
      excludedTools: Self.allExposedTools
    )
    codex.closeRunning()
    guard case .tool(let closed)? = codex.committed.last else {
      return XCTFail("closeRunning で .tool が確定していない")
    }
    XCTAssertEqual(closed.status, .unknown)
    XCTAssertEqual(closed.output, "ok\nprogdone")
  }

  /// タイトルは制御文字・Bidi・Tag・ANSI/OSC を除いて単一行・上限内に収め、端末出力は
  /// ANSI/CR/Bidi/Tag を除きつつ `\n`/`\t` を保持する。本文と diff 前後テキストは原本のまま保持する。
  func testTextSanitizerStripsControlsBidiAndAnsiWhileKeepingDiffRaw() {
    let dirtyTitle = "a\u{202E}b\n\r\t\u{2028}\u{2029}c\u{0007}\u{E0041}d"
    XCTAssertEqual(HarnessTextSanitizer.sanitizeTitle(dirtyTitle), "ab cd")
    XCTAssertEqual(
      HarnessTextSanitizer.sanitizeTitle(
        "\u{1B}[1;31mred\u{1B}[0m \u{1B}]0;title\u{07}\u{1B}]8;;u\u{1B}\\ok\u{E0041}"),
      "red ok",
      "sanitizeTitle は ANSI/OSC パラメータと Unicode Tag 文字を残さず除去する")
    XCTAssertEqual(HarnessTextSanitizer.sanitizeTitle("abcdef", limit: 4), "abcd")
    XCTAssertEqual(HarnessTextSanitizer.sanitizeTitle("   \n\tabcd", limit: 4), "abcd")
    XCTAssertEqual(
      HarnessTextSanitizer.sanitizeTitle(String(repeating: " ", count: 32) + "x", limit: 4), "")
    XCTAssertNil(HarnessTextSanitizer.sanitizeOptionalTitle(" \u{202E}\u{E0041}\u{0000}\n "))

    let dirtyOutput =
      "\u{1B}[1;31merr\u{1B}[0m\u{1B}]0;title\u{07}\u{1B}]8;;u\u{1B}\\x\u{1B}Pdcs\u{1B}\\"
      + "\r\n\t\u{202E}\u{E0041}y\rz"
    XCTAssertEqual(HarnessTextSanitizer.sanitizeOutput(dirtyOutput), "errx\n\tyz")

    let rawCode = "\u{1B}[31mraw\u{202E}\r\n"
    let transcript = HarnessTranscript()
    transcript.apply(
      .agentMessageChunk(rawCode), kind: .claude, excludedTools: Self.allExposedTools)
    transcript.apply(
      .toolCall(
        makeCall(
          id: "d1", title: "edit\n\u{202E}file", status: .completed,
          content: [.diff(path: "a.swift", oldText: rawCode, newText: rawCode)]
        )),
      kind: .claude,
      excludedTools: Self.allExposedTools
    )
    XCTAssertEqual(transcript.committed[0], .message(text: rawCode))
    if case .tool(let tool) = transcript.committed[1] {
      XCTAssertEqual(tool.title, "edit file")
      XCTAssertEqual(tool.content, [.diff(path: "a.swift", oldText: rawCode, newText: rawCode)])
    } else {
      XCTFail("diff ツールが記録されていない")
    }
  }

  /// 不正な問い合わせ回答はキューから項目を除かずにエラーを返し、
  /// 既にキャンセル済みの `Task` による許可登録は永久待機せず即 `.cancelled` を返す。
  func testInquiryQueueValidatesBeforeRemovalAndHandlesPreCancelledPermission() throws {
    let queue = HarnessInquiryQueue()
    let permOption = HarnessACPPermissionOption(optionId: "allow", name: "Allow", kind: .allowOnce)
    var outcome: HarnessACPPermissionOutcome?
    var p1Notified = false
    let permTask = Task { @MainActor in
      outcome = await queue.enqueuePermission(
        sessionId: "s1",
        inquiry: .init(toolCallId: "t1", title: "run", kind: nil, options: [permOption]),
        onChanged: { p1Notified = true }
      )
    }
    pumpMain(until: { queue.items.count == 1 }, timeout: 2)
    XCTAssertTrue(
      p1Notified,
      "通常許可登録では onChanged が同期発火する（対: 本テスト後半の事前キャンセル登録）")
    let qId = queue.enqueueQuestion(
      sessionId: "s1",
      questions: [.init(question: "q", header: "h", options: [], multiSelect: false)],
      onAnswer: { _ in }
    )

    XCTAssertThrowsError(try queue.answer(id: "missing", with: .permission(optionId: "allow"))) {
      XCTAssertEqual($0 as? HarnessHubError, .inquiryNotFound("missing"))
    }
    XCTAssertThrowsError(try queue.answer(id: "p1", with: .question(answers: ["x"]))) {
      XCTAssertEqual($0 as? HarnessHubError, .inquiryAnswerTypeMismatch(inquiryId: "p1"))
    }
    XCTAssertThrowsError(try queue.answer(id: "p1", with: .permission(optionId: "nope"))) {
      XCTAssertEqual(
        $0 as? HarnessHubError, .invalidPermissionOption(inquiryId: "p1", optionId: "nope"))
    }
    XCTAssertThrowsError(try queue.answer(id: qId, with: .question(answers: []))) {
      XCTAssertEqual(
        $0 as? HarnessHubError,
        .invalidQuestionAnswerCount(inquiryId: qId, expected: 1, actual: 0)
      )
    }
    XCTAssertEqual(queue.items.map(\.id), ["p1", qId], "不正回答でキューから除去しない")

    try queue.answer(id: "p1", with: .permission(optionId: "allow"))
    pumpMain(until: { outcome == .selected(optionId: "allow") }, timeout: 2)
    permTask.cancel()
    queue.closeAll()

    // 事前キャンセル済み Task での enqueuePermission は登録せず即 .cancelled で返る。
    var cancelledOutcome: HarnessACPPermissionOutcome?
    var notified = false
    let gate = AsyncGate()
    let preCancelled = Task { @MainActor in
      _ = await gate.wait(resumeOnCancel: true)
      cancelledOutcome = await queue.enqueuePermission(
        sessionId: "s1",
        inquiry: .init(toolCallId: "t2", title: "run", kind: nil, options: [permOption]),
        onChanged: { notified = true }
      )
    }
    pumpMain(until: { gate.hasEntered }, timeout: 2)
    preCancelled.cancel()
    pumpMain(until: { cancelledOutcome == .cancelled }, timeout: 2)
    XCTAssertTrue(queue.isEmpty)
    XCTAssertFalse(notified, "事前キャンセル時は登録通知を出さない（対: 本テスト前半の p1 登録）")
  }

  func makeCall(
    id: String,
    title: String? = nil,
    name: String? = nil,
    kind: String? = nil,
    status: HarnessACPToolStatus? = nil,
    content: [HarnessACPToolContent]? = nil,
    rawInput: HarnessJSONValue? = nil,
    meta: [String: HarnessJSONValue]? = nil
  ) -> HarnessACPToolCallInfo {
    HarnessACPToolCallInfo(
      toolCallId: id,
      title: title,
      name: name,
      kind: kind,
      status: status,
      content: content,
      rawInput: rawInput,
      meta: meta
    )
  }
}
