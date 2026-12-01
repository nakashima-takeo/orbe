import AppKit

/// 結果の係——PR のレビューとチェックの結果を読み、最後に読めた結果と読みの失敗を持つ。PR ごとの状態が 1 つ持ち、見ている者の
/// 増減（`isWatched`）・中身を読み直すきっかけ・レビューの送信の後に `reload` を呼ぶ。結果は diff の行に置かないので、中身と
/// レビューのやりとりの版を揃える読みには入らない。
///
/// 読むのは見ている者がいる間だけ。読んでいる間に来た読み直しは、終わった後に 1 回だけ読む。読めたら前の失敗を外し、読めなければ
/// 前の結果を残して失敗を持つ。答えが前と同じ値なら、値を書かず、知らせ（`onChange`）も出さない。
///
/// 見ている者がいて Orbe が前面の間は、定期にも読む。いつ読むかは `PrResultsSchedule` が決め、係は時計と問い合わせだけを持つ。
/// 答えが届いた・見ている者が現れた／去った・Orbe が前面に戻った／背後へ回ったときに予約を張り直す（過ぎていればすぐ読む）。
@MainActor @Observable
final class PrResultsReader {
  private struct Weak {
    weak var reader: PrResultsReader?
  }

  /// 最後に読めた結果。
  private(set) var results: GitHubPullRequestResults?
  /// 最後の読みの失敗。次に読めたら消える（読み直している間は前の失敗を残す）。
  private(set) var failure: GitHubFailure?
  var isWatched: Bool {
    get { schedule.isWatched }
    set {
      schedule.isWatched = newValue
      rearm()
    }
  }
  /// 結果か失敗が変わった。
  @ObservationIgnored var onChange: () -> Void = {}
  @ObservationIgnored private let read:
    (@escaping (Result<GitHubPullRequestResults, GitHubFailure>) -> Void) -> Void
  @ObservationIgnored private var schedule: PrResultsSchedule
  @ObservationIgnored private var readAgain = false
  @ObservationIgnored private var timer: DispatchWorkItem?

  private static var live: [Weak] = []
  private static var activation: [NSObjectProtocol] = []

  init(
    read: @escaping (@escaping (Result<GitHubPullRequestResults, GitHubFailure>) -> Void) -> Void
  ) {
    self.read = read
    schedule = PrResultsSchedule(isAppActive: NSApplication.shared.isActive)
    Self.observeActivation()
    Self.live.removeAll { $0.reader == nil }
    Self.live.append(Weak(reader: self))
  }

  /// Orbe が前面に戻れば予約し直し（過ぎていればすぐ読む）、背後へ回れば予約を捨てる。窓が背後にあるだけ（Orbe の別の窓を
  /// 使っている）なら止めない。
  private static func observeActivation() {
    guard activation.isEmpty else { return }
    let center = NotificationCenter.default
    activation = [
      NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
    ]
    .map { name in
      center.addObserver(forName: name, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated {
          let active = name == NSApplication.didBecomeActiveNotification
          for reader in live.compactMap(\.reader) {
            reader.schedule.isAppActive = active
            reader.rearm()
          }
        }
      }
    }
  }

  /// 結果を読み直す（見ている者がいるときだけ）。
  func reload() {
    guard schedule.isWatched else { return }
    guard !schedule.isReading else {
      readAgain = true
      return
    }
    cancelTimer()
    schedule.readDidStart()
    read { [weak self] result in
      guard let self else { return }
      schedule.readDidFinish(result, at: Date())
      if take(result) { onChange() }
      if readAgain {
        readAgain = false
        reload()
      }
      rearm()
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

  /// 読める間は、次の読みを判断の間の後に予約する（過ぎていればすぐ）。読めなくなったら予約を捨てる。時刻は壁の時計で数える
  /// （スリープの間も進む）。
  private func rearm() {
    cancelTimer()
    guard let delay = schedule.delay(at: Date()) else { return }
    let item = DispatchWorkItem { [weak self] in
      self?.timer = nil
      self?.reload()
    }
    timer = item
    DispatchQueue.main.asyncAfter(wallDeadline: .now() + delay, execute: item)
  }

  private func cancelTimer() {
    timer?.cancel()
    timer = nil
  }
}
