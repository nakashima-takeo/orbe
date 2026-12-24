import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 0 ターン目ドラフトの構成 `HarnessDraftConfig` の不変条件と、`HarnessTabBody` のドラフト・初回接続操作が
/// 未送信の初回入力を 1 回の `.bodyChanged` で入力欄へ戻す（または終了用の取消では捨てる）契約を守る。
///
/// 壊れると何が起きるか。空のモデル ID が指定モデルとして残り接続に失敗する。CLI 未解決のドラフトに
/// モデルだけが残る。接続の失敗・中断で書いた依頼が消える、または接続中のドラフト変更が接続内容と食い違う。
extension HarnessStreamStateAndMappingTests {
  /// CLI とモデルの選択はモデル ID の前後空白を除き、空文字を CLI 既定へ正規化する。CLI 未解決ではモデルを持たず、
  /// 未解決の CLI だけを補える。承認ポリシーは利用者が明示していない間だけ設定値へ追従する。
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

  /// 初回接続の失敗・中断・早期終了は未送信の初回入力を 1 回の `.bodyChanged` で出どころへ戻し、終了・閉鎖用の
  /// 取消は戻さずに捨てる。接続中はドラフトの変更を受け付けない。
  func testFreshConnectOperationsRecoverUnsentFirstInputInSingleChange() {
    let body = HarnessTabBody(
      conversationId: UUID(), cwd: TestScratch.caseDir.path, hostView: HarnessTabHostView(),
      binding: .fresh(draft: HarnessDraftConfig(kind: nil)))
    defer { body.detachForClose() }
    var recovered: [HarnessHumanInput?] = []
    body.onChange = { change in
      if case .bodyChanged(let input) = change { recovered.append(input) }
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
    XCTAssertEqual(recovered, [nil], "接続開始は 1 回だけ通知し、戻すものは無い")
    body.updateFreshDraft { $0.select(kind: .codex, model: nil) }
    XCTAssertNil(body.draftConfig?.kind, "接続中はドラフトの変更を受け付けない")
    let agyOnly = HarnessFallbackFixtures.statuses(available: [.agy])
    body.cancelFreshConnect(
      refreshedBy: HarnessWorkspaceInspection(
        settings: EffectiveSettings(SettingsLayer()),
        environment: HarnessDraftEnvironment(adapterStatuses: agyOnly),
        config: .emptyAvailable, workspaceId: nil,
        policy: HarnessFallbackFixtures.policy(available: [.agy])))
    XCTAssertEqual(recovered, [nil, .composer("中断する依頼")], "中断は 1 回の通知で初回入力を戻す")
    XCTAssertFalse(body.isConnecting)
    XCTAssertNil(body.pendingFirstInput)
    XCTAssertEqual(body.draftConfig?.kind, .agy, "未解決の CLI は中断時に導入済みの CLI で補う")

    recovered.removeAll()
    begin("失敗する依頼")
    body.failConnectTask(
      token: token, binding: .fresh(draft: HarnessDraftConfig(kind: .agy), failure: .other("x")),
      recoverUnsentFirstInput: true)
    XCTAssertEqual(recovered, [nil, .composer("失敗する依頼")])
    XCTAssertEqual(body.connectFailure, .other("x"))

    recovered.removeAll()
    begin("早期終了する依頼")
    body.finishConnectTask(token: token)
    XCTAssertEqual(recovered, [nil, .composer("早期終了する依頼")], "接続せずに終わった初回入力も黙って消さない")

    recovered.removeAll()
    begin("終了で捨てる依頼")
    body.cancelResumeTask()
    XCTAssertEqual(recovered, [nil, nil], "終了・閉鎖用の取消は戻さない")
    XCTAssertNil(body.pendingFirstInput)
  }
}
