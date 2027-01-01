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

  func controlMarkRead(_ request: MarkReadRequest) throws(ControlError) -> MarkReadReply {
    readMarks.append(request)
    if let domainFailure { throw domainFailure }
    return MarkReadReply(outcome: .superseded)
  }
}
