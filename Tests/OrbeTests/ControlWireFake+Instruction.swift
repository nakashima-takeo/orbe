import Foundation
import OrbeRemoteWire

@testable import Orbe

extension FakeControlTarget {
  func controlSendInstruction(_ request: SendInstructionRequest) throws(ControlError)
    -> RemoteRequestLog.Started<SendInstructionReply>
  {
    instructions.append(request)
    if let domainFailure { throw domainFailure }
    let outcome = instructionOutcome
    return RemoteRequestLog.Started(ifInterrupted: SendInstructionReply(outcome: .unknown)) { _ in
      await outcome()
    }
  }

  func controlCancelInstruction(
    _ request: CancelInstructionRequest
  ) throws(ControlError) -> CancelInstructionReply {
    cancellations.append(request)
    if let domainFailure { throw domainFailure }
    return CancelInstructionReply(outcome: cancellations.count == 1 ? .cancelled : .notFound)
  }

  func controlCancelStart(_ startId: UUID) -> RemoteRequestLog.Started<CancelStartReply> {
    cancelledStarts.append(startId)
    return RemoteRequestLog.Started(ifInterrupted: CancelStartReply(outcome: .unknown)) { _ in
      CancelStartReply(outcome: .cancelled)
    }
  }

  func controlDismissFailedStart(tabId: Int, stateChangedAt: RemoteTimestamp) {
    dismissedFailedStarts.append(
      DismissedFailedStart(tabId: tabId, stateChangedAt: stateChangedAt))
  }

  func controlMarkRead(_ request: MarkReadRequest) throws(ControlError) -> MarkReadReply {
    readMarks.append(request)
    if let domainFailure { throw domainFailure }
    return MarkReadReply(outcome: .superseded)
  }
}
