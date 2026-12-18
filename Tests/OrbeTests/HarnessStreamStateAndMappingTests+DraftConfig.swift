import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 0 ターン目ドラフトの構成 `HarnessDraftConfig` の不変条件と、`HarnessTabBody` のドラフト・初回接続操作が
/// 未送信の初回入力を 1 回の `.bodyChanged` で入力欄へ戻す（または終了用の取消では捨てる）契約を守る。
///
/// 壊れると何が起きるか。別 CLI へ切り替えても前の CLI のモデル ID が残って接続に失敗する。空のモデル ID が
/// 明示指定として残る。接続の失敗・中断で書いた依頼が消える、または接続中のドラフト変更が接続内容と食い違う。
extension HarnessStreamStateAndMappingTests {
  /// 別 CLI への切替で明示モデルを消し、同じ CLI の再選択では保つ。空文字のモデル指定は既定モデル選択へ正規化し、
  /// `kind == nil` では明示モデルも明示 CLI も持たない。未明示の項目だけが設定・環境の変化へ追従する。
  func testDraftConfigInvariants() {
    var draft = HarnessDraftConfig(kind: .claude)
    XCTAssertFalse(draft.kindIsExplicit)
    draft.selectExplicitModel("  claude-sonnet-4-6 ", for: .claude)
    XCTAssertEqual(draft.explicitModel, "claude-sonnet-4-6", "前後空白を除く")
    XCTAssertTrue(draft.kindIsExplicit, "モデル指定は対象 CLI も明示確定する")
    draft.selectCLI(.claude)
    XCTAssertEqual(draft.explicitModel, "claude-sonnet-4-6", "同じ CLI の再選択は明示モデルを保つ")
    draft.selectCLI(.codex)
    XCTAssertEqual(draft.kind, .codex)
    XCTAssertNil(draft.explicitModel, "別 CLI への切替で明示モデルを消す")

    draft.selectExplicitModel("gpt-5.4", for: .codex)
    draft.selectExplicitModel("   ", for: .agy)
    XCTAssertEqual(draft.kind, .agy)
    XCTAssertNil(draft.explicitModel, "空文字は既定モデル選択として扱う")
    XCTAssertTrue(draft.kindIsExplicit)

    let unresolved = HarnessDraftConfig(kind: nil, kindIsExplicit: true, explicitModel: "gpt-5.4")
    XCTAssertNil(unresolved.explicitModel, "CLI 未解決では明示モデルを持たない")
    XCTAssertFalse(unresolved.kindIsExplicit, "CLI 未解決では明示 CLI にしない")
    let blankModel = HarnessDraftConfig(kind: .codex, explicitModel: " \n")
    XCTAssertNil(blankModel.explicitModel)
    XCTAssertFalse(blankModel.kindIsExplicit)
    let withModel = HarnessDraftConfig(kind: .codex, explicitModel: "gpt-5.4")
    XCTAssertTrue(withModel.kindIsExplicit, "明示モデルを持つなら CLI も明示")

    var implicit = HarnessDraftConfig(kind: .claude, approvalPolicy: .auto)
    XCTAssertTrue(implicit.applyImplicit(resolvedKind: .set(.codex), approvalPolicy: .set(.never)))
    XCTAssertEqual(implicit.kind, .codex)
    XCTAssertEqual(implicit.approvalPolicy, .never)
    XCTAssertFalse(implicit.applyImplicit(resolvedKind: .set(.codex)), "同じ CLI への追従は変化なし")
    implicit.selectCLI(.agy)
    implicit.selectApprovalPolicy(.auto)
    XCTAssertFalse(implicit.applyImplicit(resolvedKind: .set(nil), approvalPolicy: .set(.never)))
    XCTAssertEqual(implicit.kind, .agy, "明示選択した CLI は設定変化で上書きしない")
    XCTAssertEqual(implicit.approvalPolicy, .auto, "明示選択した承認ポリシーは上書きしない")
    XCTAssertEqual(
      implicit.effectiveModel(defaultModels: [.agy: "gemini-3-pro"]), "gemini-3-pro",
      "明示モデルが無ければ CLI 別既定モデルに従う")
  }

  /// 初回接続の失敗・中断・早期終了は未送信の初回入力を 1 回の `.bodyChanged` で入力欄へ戻し、終了・閉鎖用の
  /// 取消は戻さずに捨てる。接続中はドラフトの変更を受け付けない。
  func testFreshConnectOperationsRecoverUnsentFirstInputInSingleChange() {
    let body = HarnessTabBody(
      conversationId: UUID(), cwd: TestScratch.caseDir.path, hostView: HarnessTabHostView(),
      binding: .fresh(draft: HarnessDraftConfig(kind: .claude)))
    defer { body.detachForClose() }
    var recovered: [String?] = []
    body.onChange = { change in
      if case .bodyChanged(let input) = change { recovered.append(input) }
    }
    let gate = AsyncGate()
    defer { gate.release() }
    var token: UInt64 = 0
    let begin = { (input: String) in
      body.beginConnectTask(pendingFirstInput: input) { next in
        token = next
        return Task { _ = await gate.wait(resumeOnCancel: true) }
      }
    }

    begin("中断する依頼")
    XCTAssertEqual(recovered, [nil], "接続開始は 1 回だけ通知し、入力欄へ戻すものは無い")
    body.updateFreshDraft { $0.selectCLI(.codex) }
    XCTAssertEqual(body.draftConfig?.kind, .claude, "接続中はドラフトの変更を受け付けない")
    var agyDefault = SettingsLayer()
    agyDefault[SettingKeys.harnessDefaultAgent] = "agy"
    body.cancelFreshConnect(
      refreshedBy: HarnessWorkspaceInspection(
        settings: EffectiveSettings(agyDefault), adapterStatuses: [:]))
    XCTAssertEqual(recovered, [nil, "中断する依頼"], "中断は 1 回の通知で初回入力を戻す")
    XCTAssertFalse(body.isConnecting)
    XCTAssertNil(body.pendingFirstInput)
    XCTAssertEqual(body.draftConfig?.kind, .agy, "接続中に変わった未明示の CLI を中断時に引き取る")

    recovered.removeAll()
    begin("失敗する依頼")
    body.failConnectTask(
      token: token, binding: .fresh(draft: HarnessDraftConfig(kind: .agy), failure: .other("x")),
      recoverUnsentFirstInput: true)
    XCTAssertEqual(recovered, [nil, "失敗する依頼"])
    XCTAssertEqual(body.connectFailure, .other("x"))

    recovered.removeAll()
    begin("早期終了する依頼")
    body.finishConnectTask(token: token)
    XCTAssertEqual(recovered, [nil, "早期終了する依頼"], "接続せずに終わった初回入力も黙って消さない")

    recovered.removeAll()
    begin("終了で捨てる依頼")
    body.cancelResumeTask()
    XCTAssertEqual(recovered, [nil, nil], "終了・閉鎖用の取消は入力欄へ戻さない")
    XCTAssertNil(body.pendingFirstInput)
  }
}
