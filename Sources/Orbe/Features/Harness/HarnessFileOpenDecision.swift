import Foundation

struct HarnessFileOpenRequest: Equatable, Sendable {
  enum Position: Equatable, Sendable {
    case pointed(Line)
    case suggested(Line)
    case heading(String)
  }

  enum Line: Equatable, Sendable {
    case file(UntrustedLink.LineTarget)
    case diff(number: Int, newText: String)
  }

  let path: String
  let position: Position?
}

struct HarnessFileConfirmation: Equatable {
  enum Subject: Equatable {
    case target(UntrustedLink.Target)
    case unclassified(URL)
  }

  enum Reason: Equatable {
    case unclassified
    case externalGitRepository
    case outsideWorkingLocation
  }

  let subject: Subject
  let url: URL
  let reason: Reason
}

enum HarnessFileOpenDecision: Equatable {
  case open(UntrustedLink.Target)
  case confirm(HarnessFileConfirmation)
  case missing
  case block(UntrustedLink.BlockReason)

  static func decide(_ decision: UntrustedLink.Decision, cwd: String) -> HarnessFileOpenDecision {
    switch decision {
    case .block(.inaccessibleFile): return .missing
    case .block(let reason): return .block(reason)
    case .confirm(let url):
      let place = place(of: url, cwd: cwd)
      return .confirm(
        HarnessFileConfirmation(
          subject: .unclassified(url), url: url,
          reason: place == .inside ? .unclassified : .outsideWorkingLocation))
    case .allow(let target):
      let url = target.location
      let place = place(of: url, cwd: cwd)
      guard place != .inside else { return .open(target) }
      let isExternalText =
        if case .text = target { place == .externalRepository } else { false }
      return .confirm(
        HarnessFileConfirmation(
          subject: .target(target), url: url,
          reason: isExternalText ? .externalGitRepository : .outsideWorkingLocation))
    }
  }

  private enum Place {
    case inside
    case externalRepository
    case outside
  }

  private static func place(of url: URL, cwd: String) -> Place {
    let path = GitWorktreeRoot.normalizedPath(url.path)
    let directory = url.hasDirectoryPath ? path : (path as NSString).deletingLastPathComponent
    let repository = GitWorktreeRoot.locate(cwd: directory)
    let ownRepository = GitWorktreeRoot.locate(cwd: cwd)
    guard FileManager.default.fileExists(atPath: cwd), repository == ownRepository else {
      return repository == nil ? .outside : .externalRepository
    }
    let root = ownRepository ?? GitWorktreeRoot.normalizedPath(cwd)
    let isUnderRoot = path == root || path.hasPrefix(root == "/" ? root : root + "/")
    return isUnderRoot ? .inside : .outside
  }
}

extension UntrustedLink.Target {
  fileprivate var location: URL {
    switch self {
    case .url(let url), .text(let url, _), .typed(let url, _), .folder(let url): url
    }
  }
}
