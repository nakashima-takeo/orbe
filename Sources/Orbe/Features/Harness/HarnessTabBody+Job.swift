import Foundation

extension HarnessTabBody {
  var isHeldByJob: Bool {
    if case .live(let hub) = binding { hub.owner == .job } else { false }
  }

  var isAwaitingJob: Bool {
    if case .awaitingJob = binding { true } else { false }
  }

  @MainActor
  func awaitJob(_ saved: HarnessSavedConversation) {
    guard !isClosed else { return }
    batchProjection {
      batchBodyChange {
        resetConnectionLocked()
        _ = takePendingFirstInput()
        applySavedConversation(saved)
        binding = .awaitingJob(saved)
      }
    }
  }
}
