import Foundation

/// 結果の係——PR のレビューとチェックの結果を読み、最後に読めた結果と読みの失敗を持つ。PR ごとの状態が 1 つ持ち、見ている者の
/// 増減（`isWatched`）・中身を読み直すきっかけ・レビューの送信の後に `reload` を呼ぶ。結果は diff の行に置かないので、中身と
/// レビューのやりとりの版を揃える読みには入らない。
///
/// 読むのは見ている者がいる間だけ。読んでいる間に来た読み直しは、終わった後に 1 回だけ読む。読めたら前の失敗を外し、読めなければ
/// 前の結果を残して失敗を持つ。答えが前と同じ値なら、値を書かず、知らせ（`onChange`）も出さない。
@MainActor @Observable
final class PrResultsReader {
  /// 最後に読めた結果。
  private(set) var results: GitHubPullRequestResults?
  /// 最後の読みの失敗。次に読めたら消える（読み直している間は前の失敗を残す）。
  private(set) var failure: GitHubFailure?
  @ObservationIgnored var isWatched = false
  /// 結果か失敗が変わった。
  @ObservationIgnored var onChange: () -> Void = {}
  @ObservationIgnored private let read:
    (@escaping (Result<GitHubPullRequestResults, GitHubFailure>) -> Void) -> Void
  @ObservationIgnored private var isReading = false
  @ObservationIgnored private var readAgain = false

  init(
    read: @escaping (@escaping (Result<GitHubPullRequestResults, GitHubFailure>) -> Void) -> Void
  ) {
    self.read = read
  }

  /// 結果を読み直す（見ている者がいるときだけ）。
  func reload() {
    guard isWatched else { return }
    guard !isReading else {
      readAgain = true
      return
    }
    isReading = true
    read { [weak self] result in
      guard let self else { return }
      isReading = false
      if take(result) { onChange() }
      if readAgain {
        readAgain = false
        reload()
      }
    }
  }

  /// 答えを取り込む。値が変わったら true。
  private func take(_ result: Result<GitHubPullRequestResults, GitHubFailure>) -> Bool {
    switch result {
    case .success(let read):
      guard read != results || failure != nil else { return false }
      if read != results { results = read }
      if failure != nil { failure = nil }
    case .failure(let reason):
      guard reason != failure else { return false }
      failure = reason
    }
    return true
  }
}
