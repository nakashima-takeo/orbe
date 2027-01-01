import Foundation

extension HarnessTabBody {
  var connectFailure: HarnessConnectFailure? {
    switch binding {
    case .fresh(_, _, let failure), .saved(_, let failure):
      failure
    case .dormant, .awaitingJob, .live, .failed, .unavailable:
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

  @MainActor
  var firstInputToResend: HarnessHumanInput? {
    guard autoResendsFirstInput, let failed = failedFirstInput,
      HarnessSlashCommandParser.parseModelCommand(failed.text) == nil, !isBeingEdited(failed)
    else { return nil }
    if let seq = failed.stashSeq, stash.item(seq: seq)?.text != failed.text { return nil }
    return failed
  }

  func setPendingFirstInput(_ input: HarnessHumanInput) {
    let isBlank = input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    pendingFirstInput = isBlank ? nil : input
  }

  func takePendingFirstInput() -> HarnessHumanInput? {
    defer { pendingFirstInput = nil }
    return pendingFirstInput
  }

  @MainActor
  @discardableResult
  func recoverPendingFirstInputLocked() -> HarnessHumanInput? {
    guard let unsent = takePendingFirstInput() else { return nil }
    guard unsent.origin == .composer, !acceptUnsentFirstInput(unsent.text) else { return unsent }
    return stash.add(unsent.text).map(HarnessHumanInput.stash)
  }

  @MainActor
  func failFreshConnectImmediately(
    draft: HarnessDraftConfig,
    environment: HarnessDraftEnvironment,
    failure: HarnessConnectFailure,
    pendingFirstInput: HarnessHumanInput? = nil
  ) {
    guard !isClosed else { return }
    batchProjection {
      batchBodyChange {
        resetConnectionLocked()
        if let pendingFirstInput {
          setPendingFirstInput(pendingFirstInput)
        } else {
          _ = takePendingFirstInput()
        }
        applyConnectFailureLocked(
          binding: .fresh(draft: draft, environment: environment, failure: failure),
          recoverUnsentFirstInput: true)
      }
      recomputeProjection()
    }
  }

  @MainActor
  func failSavedConnectImmediately(
    _ saved: HarnessSavedConversation, failure: HarnessConnectFailure
  ) {
    guard !isClosed else { return }
    batchProjection {
      batchBodyChange {
        resetConnectionLocked()
        _ = takePendingFirstInput()
        applySavedConversation(saved, failure: failure)
      }
    }
  }

  @MainActor
  func applyFreshDraft(_ draft: HarnessDraftConfig, environment: HarnessDraftEnvironment) {
    guard !isClosed else { return }
    batchProjection {
      batchBodyChange {
        resetConnectionLocked()
        binding = .fresh(draft: draft, environment: environment, failure: nil)
      }
      recomputeProjection()
    }
  }

  @MainActor
  func cancelResumeTask() {
    batchProjection {
      batchBodyChange {
        resetConnectionLocked()
        _ = takePendingFirstInput()
      }
      recomputeProjection()
    }
  }

  @MainActor
  func cancelFreshConnect(refreshedBy inspection: HarnessWorkspaceInspection? = nil) {
    guard !isClosed, isConnecting, case .fresh(var draft, let currentEnvironment, _) = binding
    else { return }
    if let inspection {
      draft.fillUnresolvedKind(from: inspection.makeInitialDraft())
      draft.applyImplicitApprovalPolicy(inspection.approvalPolicy)
    }
    let nextBinding = HarnessTabBinding.fresh(
      draft: draft, environment: inspection?.environment ?? currentEnvironment, failure: nil)
    batchProjection {
      batchBodyChange {
        resetConnectionLocked()
        recoverPendingFirstInputLocked()
        binding = nextBinding
      }
      recomputeProjection()
    }
  }

  @MainActor
  func updateFreshDraft(_ mutate: (inout HarnessDraftConfig) -> Void, clearFailure: Bool = false) {
    guard !isClosed, !isConnecting, case .fresh(var draft, let environment, let failure) = binding
    else { return }
    let before = draft
    mutate(&draft)
    let nextFailure = clearFailure ? nil : failure
    let bindingChanged = draft != before || nextFailure != failure
    let clearsUnread = clearFailure && hasUnreadConnectFailure
    guard bindingChanged || clearsUnread else { return }
    batchProjection {
      if clearsUnread { clearUnreadConnectFailure() }
      if bindingChanged {
        binding = .fresh(draft: draft, environment: environment, failure: nextFailure)
      }
    }
  }

  @MainActor
  func updateDraftEnvironment(
    _ environment: HarnessDraftEnvironment,
    refresh: (inout HarnessDraftConfig, HarnessConnectFailure?) -> HarnessConnectFailure?
  ) {
    guard !isClosed, !isConnecting,
      case .fresh(var draft, let currentEnvironment, let failure) = binding
    else { return }
    let before = draft
    let nextFailure = refresh(&draft, failure)
    guard draft != before || environment != currentEnvironment || nextFailure != failure else {
      return
    }
    binding = .fresh(draft: draft, environment: environment, failure: nextFailure)
  }

  @MainActor
  func clearConnectFailure() {
    guard !isClosed, !isConnecting else { return }
    switch binding {
    case .fresh:
      updateFreshDraft({ _ in }, clearFailure: true)
    case .saved(let saved, .some):
      binding = .saved(saved, failure: nil)
    case .dormant, .saved, .awaitingJob, .live, .failed, .unavailable:
      break
    }
  }
}
