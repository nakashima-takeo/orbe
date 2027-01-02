import Foundation

extension HarnessTabBody {
  var isConnecting: Bool { activeConnectTask != nil }
  var connectingStartedAt: Date? { activeConnectTask?.startedAt }
  var connectingTarget: HarnessConnectTarget? { activeConnectTask?.connectingTarget }
  var resumeTask: Task<Void, Never>? { activeConnectTask?.task }

  @MainActor
  func isCurrentConnectTask(token: UInt64) -> Bool { activeConnectTask?.token == token }

  @MainActor
  func beginConnectTask(
    initialBinding: HarnessTabBinding? = nil, connectingTarget: HarnessConnectTarget? = nil,
    pendingFirstInput: HarnessHumanInput? = nil, make: (UInt64) -> Task<Void, Never>
  ) {
    guard !isClosed else { return }
    batchProjection {
      batchBodyChange {
        resetConnectionLocked()
        connectTaskToken &+= 1
        if let pendingFirstInput { setPendingFirstInput(pendingFirstInput) }
        if let initialBinding { binding = initialBinding }
        let token = connectTaskToken
        activeConnectTask = ActiveConnectTask(
          token: token, startedAt: now(), connectingTarget: connectingTarget, task: make(token))
      }
      recomputeProjection()
    }
  }

  @MainActor
  @discardableResult
  func completeConnectTask(token: UInt64, attaching hub: HarnessHub) -> Bool {
    guard !isClosed, isCurrentConnectTask(token: token),
      hub.conversationId == conversationId.uuidString
    else { return false }
    batchProjection {
      batchBodyChange {
        activeConnectTask = nil
        attachLiveHubInsideBatch(hub)
      }
      recomputeProjection()
    }
    return true
  }

  @MainActor
  func failConnectTask(
    token: UInt64, binding failureBinding: HarnessTabBinding, recoverUnsentFirstInput: Bool
  ) {
    guard !isClosed, isCurrentConnectTask(token: token) else { return }
    batchProjection {
      batchBodyChange {
        activeConnectTask = nil
        applyConnectFailureLocked(
          binding: failureBinding, recoverUnsentFirstInput: recoverUnsentFirstInput)
      }
      recomputeProjection()
    }
  }

  @MainActor
  func finishConnectTask(token: UInt64) {
    guard isCurrentConnectTask(token: token) else { return }
    batchProjection {
      batchBodyChange {
        activeConnectTask = nil
        clearConnectFailureLocked()
        if case .fresh = binding { recoverPendingFirstInputLocked() }
        _ = takePendingFirstInput()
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

  func resetConnectionLocked() {
    rebind = nil
    clearConnectFailureLocked()
    cancelActiveConnectTaskLocked()
  }

  func cancelActiveConnectTaskLocked() {
    connectTaskToken &+= 1
    activeConnectTask?.task.cancel()
    activeConnectTask = nil
  }
}
