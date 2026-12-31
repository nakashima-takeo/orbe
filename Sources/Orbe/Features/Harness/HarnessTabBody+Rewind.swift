import Foundation

struct HarnessRewindSubmission: Equatable, Sendable {
  let entryIndex: Int
  let text: String
  let settings: HarnessRewindSettings
}

struct HarnessTabRewind {
  let draft: String
  var submission: HarnessRewindSubmission?
  var task: Task<Void, Never>?
}

extension HarnessTabBody {
  @MainActor
  func beginRewind(holding draft: String) {
    rewind = HarnessTabRewind(draft: draft)
  }

  @MainActor
  func endRewind() -> String? {
    defer { rewind = nil }
    return rewind?.draft
  }

  @MainActor
  func submitRewind(_ submission: HarnessRewindSubmission) {
    guard case .live(let hub) = binding, rewind != nil else { return }
    rewind?.submission = submission
    rewind?.task = Task { @MainActor [weak self] in
      do throws(HarnessRewindFailure) {
        try await hub.rewind(to: submission.entryIndex, sending: submission.text)
        self?.completeRewind(submission)
      } catch {
        self?.failRewind(submission, hasFailed: error == .notConnected)
      }
    }
    onChange?(.rewindChanged)
  }

  @MainActor
  func cancelRewindSubmission() {
    rewind?.task?.cancel()
  }

  @MainActor
  func settleRewind() {
    guard let interrupted = rewind else { return }
    rewind = nil
    interrupted.task?.cancel()
    if let submission = interrupted.submission { stash.add(submission.text) }
  }

  @MainActor
  private func completeRewind(_ submission: HarnessRewindSubmission) {
    guard let completed = rewind, completed.submission == submission else { return }
    rewind = nil
    onChange?(.rewindChanged)
    if HarnessComposerModel.storableDraft(completed.draft) != nil,
      stash.add(completed.draft, fromComposer: true) == nil
    {
      onChange?(.draftLoaded(completed.draft))
    }
  }

  @MainActor
  private func failRewind(_ submission: HarnessRewindSubmission, hasFailed: Bool) {
    guard let failed = rewind, failed.submission == submission else { return }
    rewind = HarnessTabRewind(draft: failed.draft)
    if case .live = binding, acceptUnsentRewind(submission, hasFailed) { return }
    rewind = nil
    stash.add(submission.text)
    onChange?(.rewindChanged)
    onChange?(.draftLoaded(failed.draft))
  }
}
