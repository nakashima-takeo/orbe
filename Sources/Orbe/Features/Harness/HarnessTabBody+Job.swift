import Foundation

/// ジョブが使っている会話を開いているタブ。
extension HarnessTabBody {
  /// ジョブが動かしている会話を開いている。
  var isHeldByJob: Bool {
    if case .live(let hub) = binding { hub.owner == .job } else { false }
  }

  var isAwaitingJob: Bool {
    if case .awaitingJob = binding { true } else { false }
  }

  /// 保存した内容を見せて、ジョブが会話を開くか、実行が終わるのを待つ。
  @MainActor
  func awaitJob(_ saved: HarnessSavedConversation) {
    guard !isClosed else { return }
    batchProjection {
      batchBodyChange {
        resetConnectionLocked()
        applySavedConversation(saved)
        binding = .awaitingJob(saved)
      }
    }
  }
}
