import Foundation

extension PullRequestState {
  struct Ends: Hashable {
    let base: String
    let head: String
  }

  struct DiffEnds: Hashable {
    let mergeBase: String
    let head: String
    let renames: [String: String]
  }

  enum BoundsFailure: Equatable {
    case commitsMissing
    case unrelated
    case unreadable
  }

  enum Bounds: Equatable {
    case none
    case fetching(Ends)
    case ready(Ends, DiffEnds)
    case failed(Ends, BoundsFailure)

    var ends: Ends? {
      switch self {
      case .none: nil
      case .fetching(let ends), .ready(let ends, _), .failed(let ends, _): ends
      }
    }
  }
}
