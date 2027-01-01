import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessStreamStateAndMappingTests {
  func testDraftConfigInvariants() {
    var draft = HarnessDraftConfig(kind: .claude)
    draft.select(kind: .claude, model: "  claude-sonnet-4-6 ")
    XCTAssertEqual(draft.model, "claude-sonnet-4-6", "前後空白を除く")
    draft.select(kind: .codex, model: nil)
    XCTAssertEqual(draft.kind, .codex)
    XCTAssertNil(draft.model, "nil は CLI 既定")
    draft.select(kind: .agy, model: "   ")
    XCTAssertEqual(draft.kind, .agy)
    XCTAssertNil(draft.model, "空文字は CLI 既定として扱う")
    XCTAssertFalse(
      draft.fillUnresolvedKind(from: HarnessDraftConfig(kind: .claude)), "解決済みの CLI は補わない")
    XCTAssertEqual(draft.kind, .agy)

    var unresolved = HarnessDraftConfig(kind: nil, model: "gpt-5.4")
    XCTAssertNil(unresolved.model, "CLI 未解決ではモデルを持たない")
    XCTAssertFalse(unresolved.fillUnresolvedKind(from: HarnessDraftConfig()))
    XCTAssertTrue(unresolved.fillUnresolvedKind(from: HarnessDraftConfig(kind: .codex)))
    XCTAssertEqual(unresolved.kind, .codex)
    XCTAssertNil(HarnessDraftConfig(kind: .codex, model: " \n").model)

    var policy = HarnessDraftConfig(kind: .claude, approvalPolicy: .auto)
    policy.applyImplicitApprovalPolicy(.never)
    XCTAssertEqual(policy.approvalPolicy, .never)
    policy.selectApprovalPolicy(.auto)
    policy.applyImplicitApprovalPolicy(.never)
    XCTAssertEqual(policy.approvalPolicy, .auto, "明示選択した承認ポリシーは上書きしない")
  }

  private var agyOnlyInspection: HarnessWorkspaceInspection {
    let statuses = HarnessFallbackFixtures.statuses(available: [.agy])
    return HarnessWorkspaceInspection(
      settings: EffectiveSettings(SettingsLayer()),
      environment: HarnessDraftEnvironment(adapterStatuses: statuses),
      config: .emptyAvailable,
      policy: HarnessFallbackFixtures.policy(available: [.agy]))
  }

  func testFreshConnectOperationsRecoverUnsentFirstInputInSingleChange() {
    let body = HarnessTabBody(
      conversationId: UUID(), cwd: TestScratch.caseDir.path,
      binding: .fresh(draft: HarnessDraftConfig(kind: nil)))
    defer { body.detachForClose() }
    var changeCount = 0
    var states: [String] = []
    var recovered: [String] = []
    body.onEvent = { event in
      if case .agentState(let status, _) = event { states.append(status?.state ?? "clear") }
    }
    body.onChange = { change in
      if case .bodyChanged = change { changeCount += 1 }
    }
    body.acceptUnsentFirstInput = { text in
      recovered.append(text)
      return true
    }
    let gate = AsyncGate()
    defer { gate.release() }
    var token: UInt64 = 0
    let begin = { (input: String) in
      body.beginConnectTask(pendingFirstInput: .composer(input)) { next in
        token = next
        return Task { _ = await gate.wait(resumeOnCancel: true) }
      }
    }

    begin("中断する依頼")
    XCTAssertEqual(changeCount, 1, "接続開始は 1 回だけ通知する")
    XCTAssertEqual(recovered, [], "接続開始で戻すものは無い")
    body.updateFreshDraft { $0.select(kind: .codex, model: nil) }
    XCTAssertNil(body.draftConfig?.kind, "接続中はドラフトの変更を受け付けない")
    body.cancelFreshConnect(refreshedBy: agyOnlyInspection)
    XCTAssertEqual(changeCount, 2, "中断は 1 回だけ通知する")
    XCTAssertEqual(recovered, ["中断する依頼"], "中断は初回入力を戻す")
    XCTAssertFalse(body.isConnecting)
    XCTAssertNil(body.pendingFirstInput)
    XCTAssertEqual(body.draftConfig?.kind, .agy, "未解決の CLI は中断時に導入済みの CLI で補う")

    changeCount = 0
    begin("失敗する依頼")
    body.failConnectTask(
      token: token, binding: .fresh(draft: HarnessDraftConfig(kind: .agy), failure: .other("x")),
      recoverUnsentFirstInput: true)
    XCTAssertEqual(changeCount, 2)
    XCTAssertEqual(recovered.last, "失敗する依頼")
    XCTAssertEqual(body.connectFailure, .other("x"))

    changeCount = 0
    begin("早期終了する依頼")
    body.finishConnectTask(token: token)
    XCTAssertEqual(changeCount, 2)
    XCTAssertEqual(recovered.last, "早期終了する依頼", "接続せずに終わった初回入力も黙って消さない")

    changeCount = 0
    recovered.removeAll()
    begin("終了で捨てる依頼")
    body.cancelResumeTask()
    XCTAssertEqual(changeCount, 2)
    XCTAssertEqual(recovered, [], "終了・閉鎖用の取消は戻さない")
    XCTAssertNil(body.pendingFirstInput)
    XCTAssertEqual(
      states, ["working", "clear", "working", "done", "working", "clear", "working", "clear"])
  }
}
