import Foundation

final class WorktreeDeviceCreation {
  let mark: GitCreationMark
  let handle = GitRunner.Handle()
  private(set) var made: GitMarkedWorktree?
  private var isMaking = false

  init(requestId: UUID) {
    mark = GitCreationMark(creator: "remote request \(requestId.uuidString)")
  }

  var hasStoppedBeforeMaking: Bool { handle.isCancelled && !isMaking }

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
          finish(([Self.text(abort.failure, localization)] + left).joined(separator: "\n"))
        }
      },
      completion: { (result: GitMarkedWorktreeResult<String>) in
        self.isMaking = false
        switch result {
        case .added:
          self.made = new
          completion(nil)
        case .cancelledBeforeEnter:
          completion(localization.string(.conversationStartQuitting))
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
    repo.discardWorktree(path: made.path, mark: made.mark, gitHasWritten: true) { folder in
      repo.discardBranch(of: made) { branch in
        completion(Self.leftovers(of: made, folder: folder, branch: branch, localization))
      }
    }
  }

  private static func text(
    _ failure: GitMarkedWorktreeFailure<Never>, _ localization: LocalizationStore
  ) -> String {
    switch failure {
    case .cancelled: localization.string(.conversationStartQuitting)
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
