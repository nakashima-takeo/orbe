import Foundation
import OrbeRemoteClient
import OrbeRemoteWire

extension RemoteMacs {
  func queue(_ text: String, in tab: TabRef, attempt: UUID) async throws(Failure) -> QueueResult {
    let instruction = QueuedRef(tab: tab, id: attempt)
    let request = SendInstructionRequest(
      tabId: tab.id, text: text, requestId: attempt, queue: true)
    let link = link(tab.mac)
    let reply: SendInstructionReply
    do throws(Failure) {
      reply = try await send(
        attempt.uuidString, to: tab.mac,
        retryingWhile: { self.row(of: tab)?.acceptsInstruction == true },
        { link, deadline throws(RequestFailure) in
          try await link.instruct(request, by: deadline)
        })
    } catch {
      try await confirm(error, sentOver: link) { lists(instruction) }
      return .queued(isListed: true)
    }
    switch reply.outcome {
    case .queued: return .queued(isListed: await isListed(instruction, expecting: true))
    case .sent: return .sent(.started)
    case .notStarted: return .sent(.notStarted(message: reply.message))
    case .failed: throw Failure(reason: reply.message)
    case .unknown:
      if !lists(instruction) { await waitForList(of: tab.mac) }
      guard lists(instruction) else { throw .unconfirmed }
      return .queued(isListed: true)
    }
  }

  func cancel(_ instruction: QueuedRef) async throws(Failure) -> QueueCancelResult {
    let request = CancelInstructionRequest(
      tabId: instruction.tab.id, instructionId: instruction.id, requestId: UUID())
    do throws(Failure) {
      let reply = try await send(
        request.requestId.uuidString, to: instruction.tab.mac,
        { link, deadline throws(RequestFailure) in
          try await link.cancelInstruction(request, by: deadline)
        })
      switch reply.outcome {
      case .cancelled: return .cancelled
      case .notFound:
        if await isListed(instruction, expecting: false) { throw .beingSent }
        return .gone
      case .unknown: throw .unconfirmed
      }
    } catch {
      if error == .noResponse || error == .unconfirmed {
        await waitForList(of: instruction.tab.mac)
      }
      guard lists(instruction) else { return .unconfirmed }
      throw error
    }
  }

  // 一覧の変化は、応答より後に届くことがある。
  private func isListed(_ instruction: QueuedRef, expecting isListed: Bool) async -> Bool {
    await wait { [weak self] in self.map { $0.lists(instruction) == isListed } ?? true }
    if lists(instruction) != isListed { await waitForList(of: instruction.tab.mac) }
    return lists(instruction)
  }

  private func lists(_ instruction: QueuedRef) -> Bool {
    row(of: instruction.tab)?.queuedInstructions?.contains { $0.id == instruction.id } == true
  }
}
