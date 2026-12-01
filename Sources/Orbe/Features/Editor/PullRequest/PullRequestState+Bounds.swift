import Foundation

/// diff の両端の型——PR が比べる両端のコミットと、そこから求める diff の両端。
extension PullRequestState {
  /// PR が比べる両端のコミット（GitHub が返した中身の、基準のベース側のコミットと PR の先頭のコミット）。
  struct Ends: Hashable {
    let base: String
    let head: String
  }

  /// diff の両端——マージベース（古い側）、PR の先頭（新しい側）、その間の rename（新しいパス → 元のパス）。
  struct DiffEnds: Hashable {
    let mergeBase: String
    let head: String
    let renames: [String: String]
  }

  /// diff の両端が求まらない理由。
  enum BoundsFailure: Equatable {
    /// PR のコミットが手元に無く、取りに行っても揃わない（浅いクローンで、共通の祖先が浅い境界より古いときを含む）。
    case commitsMissing
    /// ベースブランチと共通のコミットがない。
    case unrelated
    /// git が読めない。
    case unreadable
  }

  /// 中身の両端ごとの、diff の両端。
  enum Bounds: Equatable {
    case none
    /// 求めている（手元に無いコミットを取りに行っている間を含む）。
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
