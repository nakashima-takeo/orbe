import Foundation

final class WorktreeDeviceCreation {
  let mark: GitCreationMark
  let handle = GitRunner.Handle()
  let hasTab: (_ folder: String) -> Bool
  private(set) var made: GitMarkedWorktree?
  private(set) var stopReason: L10nKey?
  private var isMaking = false

  init(requestId: UUID, hasTab: @escaping (_ folder: String) -> Bool) {
    mark = GitCreationMark(creator: "remote request \(requestId.uuidString)")
    self.hasTab = hasTab
  }

  var stopReasonBeforeMaking: L10nKey? { isMaking ? nil : stopReason }

  func stop(_ reason: L10nKey) {
    stopReason = stopReason ?? reason
    handle.cancel()
  }

  func add(
    _ new: GitMarkedWorktree, to repo: GitRepo, localization: LocalizationStore,
    completion: @escaping (_ failure: String?) -> Void
  ) {
    isMaking = true
    repo.addWorktree(
      new, handle: handle, validate: { () -> Never? in nil },
      onAbort: { abort, finish in
        repo.discardBranch(of: new, holding: abort.lease) { branch in
          let left = Self.leftovers(
            of: new, folder: abort.folderDiscard, branch: branch, localization)
          finish(([self.text(abort.failure, localization)] + left).joined(separator: "\n"))
        }
      },
      completion: { (result: GitMarkedWorktreeResult<String>) in
        self.isMaking = false
        switch result {
        case .added:
          self.made = new
          completion(nil)
        case .cancelledBeforeEnter:
          completion(self.text(.cancelled, localization))
        case .aborted(let failure):
          completion(failure)
        }
      })
  }

  func discard(
    from repo: GitRepo, localization: LocalizationStore,
    completion: @escaping (_ left: [String]) -> Void
  ) {
    guard let made else { return completion([]) }
    repo.discardWorktree(
      path: made.path, mark: made.mark, gitHasWritten: true, isInUse: made.isInUse
    ) { folder in
      repo.discardBranch(of: made) { branch in
        completion(Self.leftovers(of: made, folder: folder, branch: branch, localization))
      }
    }
  }

  private func text(
    _ failure: GitMarkedWorktreeFailure<Never>, _ localization: LocalizationStore
  ) -> String {
    switch failure {
    case .cancelled: localization.string(stopReason ?? .conversationStartStopped)
    case .failed(let failure): failure.text(localization)
    }
  }

  private static func leftovers(
    of new: GitMarkedWorktree, folder: GitWorktreeDiscard, branch: GitUnusedBranchDeletion,
    _ localization: LocalizationStore
  ) -> [String] {
    var left: [String] = []
    if folder == .failed {
      left.append(
        localization.format(
          .conversationStartWorktreeLeft, (new.path as NSString).abbreviatingWithTildeInPath))
    }
    switch branch {
    case .deleted, .kept(.foreign): break
    case .kept: left.append(localization.format(.conversationStartBranchLeft, new.branch))
    }
    return left
  }
}
