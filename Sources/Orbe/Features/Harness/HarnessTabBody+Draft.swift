import Foundation

/// 0 ターン目ドラフト（`.fresh`）の構成・環境・初回接続失敗を、1 回の `.bodyChanged` で確定する操作群。
/// ドラフトの変更は接続中には受け付けない（接続中の変化は中断・失敗の復帰時に最新環境として引き取る）。
extension HarnessTabBody {
  var connectFailure: HarnessConnectFailure? {
    switch binding {
    case .fresh(_, _, let failure), .saved(_, let failure):
      failure
    case .dormant, .live, .failed, .unavailable:
      nil
    }
  }

  var draftConfig: HarnessDraftConfig? {
    if case .fresh(let draft, _, _) = binding { return draft }
    return nil
  }

  var draftEnvironment: HarnessDraftEnvironment? {
    if case .fresh(_, let environment, _) = binding { return environment }
    return nil
  }

  /// 接続開始前の診断で失敗が確定したときの、接続中を経由しない失敗確定。
  @MainActor
  func failFreshConnectImmediately(
    draft: HarnessDraftConfig,
    environment: HarnessDraftEnvironment,
    failure: HarnessConnectFailure,
    pendingFirstInput: String? = nil
  ) {
    guard !isClosed else { return }
    batchProjection {
      batchBodyChange {
        if let pendingFirstInput { setPendingFirstInput(pendingFirstInput) }
        resetConnectionLocked()
        applyConnectFailureLocked(
          binding: .fresh(draft: draft, environment: environment, failure: failure),
          recoverUnsentFirstInput: true)
      }
      recomputeProjection()
    }
  }

  /// DB 未保存の空会話を復元するときの 0 ターン目ドラフト確定。
  @MainActor
  func applyFreshDraft(_ draft: HarnessDraftConfig, environment: HarnessDraftEnvironment) {
    guard !isClosed else { return }
    batchProjection {
      batchBodyChange {
        resetConnectionLocked()
        _ = takePendingFirstInput()
        binding = .fresh(draft: draft, environment: environment, failure: nil)
      }
      recomputeProjection()
    }
  }

  /// 初回接続中の中断。接続を取り消し、未送信の初回入力を入力欄へ戻し、接続中に変わった設定・環境を
  /// 未明示の項目へ反映してドラフトへ戻す。
  @MainActor
  func cancelFreshConnect(
    refreshedEnvironment: HarnessDraftEnvironment? = nil,
    implicitKind: HarnessImplicitUpdate<HarnessAgentKind?> = .unchanged,
    implicitApprovalPolicy: HarnessImplicitUpdate<HarnessApprovalPolicy> = .unchanged
  ) {
    guard !isClosed, isConnecting, case .fresh(var draft, let currentEnvironment, _) = binding
    else { return }
    draft.applyImplicit(resolvedKind: implicitKind, approvalPolicy: implicitApprovalPolicy)
    let nextBinding = HarnessTabBinding.fresh(
      draft: draft, environment: refreshedEnvironment ?? currentEnvironment, failure: nil)
    batchProjection {
      batchBodyChange {
        cancelActiveConnectTaskLocked()
        recoverPendingFirstInputLocked()
        binding = nextBinding
      }
      recomputeProjection()
    }
  }

  /// 利用者の操作によるドラフト構成の変更（CLI・モデル・承認ポリシー）。`clearFailure` なら初回接続の失敗も解除する。
  @MainActor
  func updateFreshDraft(_ mutate: (inout HarnessDraftConfig) -> Void, clearFailure: Bool = false) {
    guard !isClosed, !isConnecting, case .fresh(var draft, let environment, let failure) = binding
    else { return }
    let before = draft
    mutate(&draft)
    let nextFailure = clearFailure ? nil : failure
    guard draft != before || nextFailure != failure else { return }
    binding = .fresh(draft: draft, environment: environment, failure: nextFailure)
  }

  /// 設定・アダプタ変更によるドラフト環境と未明示項目の更新。`resolveFailure` は更新後の構成・現在の失敗・
  /// 未明示 CLI が変わったかを受け取り、次の失敗（`nil` で解除）を返す。
  @MainActor
  func updateDraftEnvironment(
    _ environment: HarnessDraftEnvironment,
    implicitKind: HarnessImplicitUpdate<HarnessAgentKind?> = .unchanged,
    implicitApprovalPolicy: HarnessImplicitUpdate<HarnessApprovalPolicy> = .unchanged,
    resolveFailure: (HarnessDraftConfig, HarnessConnectFailure?, Bool) -> HarnessConnectFailure? =
      { _, current, _ in current }
  ) {
    guard !isClosed, !isConnecting,
      case .fresh(var draft, let currentEnvironment, let failure) = binding
    else { return }
    let before = draft
    let kindChanged = draft.applyImplicit(
      resolvedKind: implicitKind, approvalPolicy: implicitApprovalPolicy)
    let nextFailure = resolveFailure(draft, failure, kindChanged)
    guard draft != before || environment != currentEnvironment || nextFailure != failure else {
      return
    }
    binding = .fresh(draft: draft, environment: environment, failure: nextFailure)
  }

  /// 初回接続失敗のバナーを閉じてドラフトへ戻る（入力欄の内容は保つ）。
  @MainActor
  func clearFreshConnectFailure() {
    guard !isClosed, !isConnecting, case .fresh(let draft, let environment, .some) = binding
    else { return }
    binding = .fresh(draft: draft, environment: environment, failure: nil)
  }
}
