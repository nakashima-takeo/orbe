import OrbeTestSupport
import XCTest

@testable import Orbe

extension PullRequestStateTests {
  private static let reviewOrderSeeds = Array(UInt64(1)...400)

  func testInterleavedWritesAndRereadsKeepTheWriteRules() throws {
    try playReviewWrites(seeds: Self.reviewOrderSeeds.prefix(40), steps: 150)
  }

  func testInterleavedWritesAndRereadsKeepTheWriteRulesAtFullScale() throws {
    try Fuzz.skipFullScaleIfExcluded()
    try playReviewWrites(seeds: Self.reviewOrderSeeds, steps: 150)
  }

  private func playReviewWrites(seeds: some Sequence<UInt64>, steps: Int) throws {
    for seed in seeds {
      gitHub = PullRequestFakeGitHub()
      key = PullRequestState.Key(
        commonDir: "/tmp/\(UUID().uuidString)",
        id: try XCTUnwrap(GitHubItemID(repo: "o/r", number: 7)))
      let state = PullRequestState.shared(for: key, source: gitHub.source)
      state.beginWatching()
      addTeardownBlock { @MainActor in state.endWatching() }
      gitHub.content = .success(content(head: "h0"))
      state.reload()
      gitHub.answersAtOnce = false
      gitHub.answersReviewAtOnce = false

      let run = ReviewWriteRun(
        state: state, gitHub: gitHub, seed: seed, consistent: seed % 2 == 1,
        content: { self.content(head: $0) })
      run.play(steps: steps)
      run.drain()
      if let violation = run.violation {
        XCTFail("種 \(seed): \(violation)\n手順: \(run.log.joined(separator: " → "))")
        return
      }
    }
  }
}

@MainActor
private final class ReviewWriteRun {
  struct Accepted {
    let request: FakeReviewRequest
    let reviewedCommit: String
    var answeredAt: Int?
    var answer: GitHubFailure?
    var results = 0
  }

  private let state: PullRequestState
  private let gitHub: PullRequestFakeGitHub
  private let content: (String) -> GitHubPullRequestContent
  private let consistent: Bool
  private var random: SplitMix
  private var accepted: [Accepted] = []
  private var sent = 0
  private var writeAnswers = 0
  private var readIssuedAt: Int?
  private var reads: Int
  private var contentReads: Int
  private var watching = true
  private var head = "h0"
  private var previousHead: String?
  private var pushes = 0
  private var pendingReview: String?
  private var answeringReadIssuedAt: Int?
  private var tag = 0
  private(set) var log: [String] = []
  private(set) var violation: String?

  init(
    state: PullRequestState, gitHub: PullRequestFakeGitHub, seed: UInt64, consistent: Bool,
    content: @escaping (String) -> GitHubPullRequestContent
  ) {
    self.state = state
    self.gitHub = gitHub
    self.content = content
    self.consistent = consistent
    random = SplitMix(seed: seed)
    reads = gitHub.reviewReads
    contentReads = gitHub.contentReads
  }

  func play(steps: Int) {
    for _ in 0..<steps where violation == nil {
      switch random.next(below: 13) {
      case 0..<2: write()
      case 2..<4:
        log.append("reload")
        state.reload()
      case 4..<6: answerRead(failing: odd(), inconsistent: odd())
      case 6..<8: answerContent(failing: odd(), inconsistent: odd())
      case 8..<10: answerWrite()
      case 10: toggleWatching()
      default: push()
      }
      check()
    }
  }

  private func odd() -> Bool { !consistent && random.next(below: 4) == 0 }

  func drain() {
    if !watching { toggleWatching() }
    check()
    answerAll()
    log.append("reload")
    state.reload()
    check()
    answerAll()
    guard violation == nil else { return }
    if let index = accepted.firstIndex(where: { $0.results != 1 }) {
      violation = "受け付けた書き込み \(index) が、応答が尽きても結果を返さない"
    } else if state.content?.headCommit != head || state.review?.headCommit != head {
      violation =
        "中身の先頭 \(state.content?.headCommit ?? "無し") とレビューのやりとりの先頭 "
        + "\(state.review?.headCommit ?? "無し") が、GitHub の先頭 \(head) で揃わない"
    }
  }

  private func answerAll() {
    for _ in 0..<200 where violation == nil {
      if readIssuedAt != nil {
        answerRead(failing: false, inconsistent: false)
      } else if !gitHub.contentRequests.isEmpty {
        answerContent(failing: false, inconsistent: false)
      } else if !gitHub.reviewWrites.isEmpty {
        answerWrite(failing: false)
      } else {
        return
      }
      check()
    }
    if violation == nil { violation = "GitHub の答えが変わらないのに、問い合わせが止まらない" }
  }

  private func write() {
    let seen = state.review?.headCommit ?? ""
    let requests: [FakeReviewRequest] = [
      .reply(GitHubReply(thread: "T1", body: "x", delivery: .toPendingReview, resolve: false)),
      .write(.setResolved(thread: "T1", true)),
      .reply(GitHubReply(thread: "T2", body: "x", delivery: .published, resolve: true)),
      .write(
        .addThread(
          path: "a", lines: .at(.new, 1), commit: random.next(below: 2) == 0 ? seen : head,
          body: "x")),
    ]
    let request = requests[random.next(below: requests.count)]
    let expected: Bool
    if case .write(.addThread(_, _, let commit, _)) = request {
      expected = commit == seen
    } else {
      let target = Self.target(of: request)
      expected = !unfinished.contains { Self.target(of: $0.request) == target }
    }
    let index = accepted.count
    let taken =
      switch request {
      case .write(let write):
        state.writeReview(write) { [weak self] in self?.finish(index, $0.failure) }
      case .reply(let reply):
        state.writeReview(reply) { [weak self] outcome in
          switch outcome {
          case .passed: self?.finish(index, nil)
          case .failed(let failure): self?.finish(index, failure)
          case .repliedOnly, .pendingReviewExists: self?.violation = "答えに無い返信の結果を返した"
          }
        }
      }
    log.append("write(\(Self.target(of: request) ?? "new"))=\(taken)")
    guard taken == expected else {
      violation = taken ? "受け付けてはいけない書き込みを受け付けた" : "受け付けるべき書き込みを拒否した"
      return
    }
    if taken { accepted.append(Accepted(request: request, reviewedCommit: seen)) }
  }

  private func answeredHead(_ inconsistent: Bool) -> String {
    inconsistent ? previousHead ?? head : head
  }

  private func answerRead(failing: Bool, inconsistent: Bool) {
    guard let issuedAt = readIssuedAt else { return }
    tag += 1
    let pending = random.next(below: 2) == 0 ? "P\(tag)" : nil
    let read = GitHubPullRequestReview(
      viewerIsAuthor: false, headCommit: answeredHead(inconsistent),
      pendingReview: pending.map { .init(id: $0, commentCount: 1) },
      threads: [
        .init(
          id: "r\(tag)", path: "a", lines: .at(.new, 1), isResolved: false, canReply: true,
          canResolve: true, canUnresolve: false, comments: [])
      ])
    gitHub.review = failing ? .failure(.unreachable) : .success(read)
    log.append("answerRead(\(failing ? "失敗" : read.headCommit))")
    let before = (state.review, state.reviewFailure, state.contentFailure)
    let current = issuedAt == writeAnswers
    readIssuedAt = nil
    answeringReadIssuedAt = issuedAt
    gitHub.answerReview()
    answeringReadIssuedAt = nil
    if state.contentFailure != before.2 {
      violation = "レビューのやりとりの読みが、中身の失敗を変えた"
    } else if !current {
      if state.review != before.0 || state.reviewFailure != before.1 {
        violation = "書き込みの応答より前に出した読みを取り込んだ"
      }
    } else if failing {
      if state.review != before.0 || state.reviewFailure != .unreachable {
        violation = "読み直しの失敗で、前に読めたものを残して失敗を持つ、にならない"
      }
    } else {
      pendingReview = pending
      if state.review != read || state.reviewFailure != nil {
        violation = "書き込みの応答の後に出した読みを取り込んで失敗を消す、にならない"
      }
    }
  }

  private func answerContent(failing: Bool, inconsistent: Bool) {
    guard !gitHub.contentRequests.isEmpty else { return }
    let read = content(answeredHead(inconsistent))
    gitHub.content = failing ? .failure(.unreachable) : .success(read)
    log.append("answerContent(\(failing ? "失敗" : read.headCommit))")
    let before = state.content
    gitHub.answerContent()
    if failing, state.content != before || state.contentFailure != .unreachable {
      violation = "中身の読みが失敗したのに、前に読めた中身を残したまま失敗を持っていない"
    } else if !failing, state.content?.headCommit != read.headCommit || state.contentFailure != nil
    {
      violation = "中身が読めたのに、取り込まれていない、または前の失敗が消えていない"
    }
  }

  private func answerWrite(failing: Bool? = nil) {
    guard let index = accepted.firstIndex(where: { $0.answeredAt == nil }),
      !gitHub.reviewWrites.isEmpty
    else { return }
    var failure: GitHubFailure?
    if failing ?? (random.next(below: 2) == 0) {
      failure = random.next(below: 2) == 0 ? .timedOut : .reason("x")
    }
    let after: String?? =
      switch random.next(below: 3) {
      case 0: .none
      case 1: .some(nil)
      default: .some("W\(index)")
      }
    writeAnswers += 1
    accepted[index].answeredAt = writeAnswers
    accepted[index].answer = failure
    pendingReview = after ?? gitHub.reviewWrites[0].pendingReview
    log.append("answerWrite(\(failure.map { "\($0)" } ?? "成功"))")
    gitHub.finishReviewWrite(pendingReview: after, failure: failure)
    if !watching, accepted[index].results == 0 {
      violation = "見ている者がいないのに、書き込み \(index) が応答の後も完了しない"
    }
  }

  private func toggleWatching() {
    if watching { state.endWatching() } else { state.beginWatching() }
    watching.toggle()
    log.append(watching ? "beginWatching" : "endWatching")
  }

  private func push() {
    pushes += 1
    previousHead = head
    head = "h\(pushes)"
    log.append("push(\(head))")
  }

  private var unfinished: [Accepted] { accepted.filter { $0.results == 0 } }

  private func finish(_ index: Int, _ failure: GitHubFailure?) {
    guard violation == nil else { return }
    let first = accepted.firstIndex { $0.results == 0 }
    accepted[index].results += 1
    if accepted[index].results > 1 {
      violation = "書き込み \(index) の結果を 2 回返した"
    } else if first != index {
      violation = "書き込み \(index) の結果を、受け付けた順より先に返した"
    } else if let answeredAt = accepted[index].answeredAt {
      if watching, (answeringReadIssuedAt ?? -1) < answeredAt {
        violation = "書き込み \(index) の結果を、応答の後の読み直しが届く前に返した"
      } else if failure != accepted[index].answer {
        violation = "書き込み \(index) の結果が、応答の失敗の種類と違う"
      }
    } else {
      violation = "書き込み \(index) の結果を、応答が届く前に返した"
    }
  }

  private func check() {
    guard violation == nil else { return }
    violation = checkReads() ?? checkAligned() ?? checkSending() ?? checkTargets()
  }

  private func checkReads() -> String? {
    let issued = gitHub.reviewReads - reads
    let issuedContent = gitHub.contentReads - contentReads
    reads = gitHub.reviewReads
    contentReads = gitHub.contentReads
    guard issued > 0 || issuedContent > 0 else { return nil }
    guard watching else { return "見ている者がいないのに問い合わせた" }
    guard gitHub.contentRequests.count <= 1 else { return "中身の読みを 2 本同時に出した" }
    guard issued > 0 else { return nil }
    guard issued == 1, readIssuedAt == nil else { return "レビューのやりとりの読みを 2 本同時に出した" }
    readIssuedAt = writeAnswers
    return nil
  }

  private func checkAligned() -> String? {
    guard consistent, watching, readIssuedAt == nil, gitHub.contentRequests.isEmpty,
      state.content?.headCommit != state.review?.headCommit
    else { return nil }
    return
      "中身の先頭 \(state.content?.headCommit ?? "無し") とレビューのやりとりの先頭 "
      + "\(state.review?.headCommit ?? "無し") が食い違ったまま、読むのをやめた"
  }

  private func checkSending() -> String? {
    guard let sending = gitHub.reviewWrites.first else { return nil }
    guard gitHub.reviewWrites.count == 1 else { return "書き込みを 2 本同時に送った" }
    guard let index = accepted.firstIndex(where: { $0.results == 0 }),
      sending.request == accepted[index].request
    else { return "受け付けた順に送っていない" }
    guard index == sent else { return nil }
    sent += 1
    guard sending.pendingReview == pendingReview else {
      return "未送信のレビューを \(pendingReview ?? "無し") でなく \(sending.pendingReview ?? "無し") と名指しした"
    }
    guard sending.reviewedCommit == accepted[index].reviewedCommit else {
      return "受け付けた時点の先頭 \(accepted[index].reviewedCommit) でなく \(sending.reviewedCommit) を添えた"
    }
    return nil
  }

  private func checkTargets() -> String? {
    for target in ["T1", "T2"] {
      let busy = unfinished.contains { Self.target(of: $0.request) == target }
      let shown = state.isWritingReview(.thread(target))
      if shown != busy { return "\(target) が走っているかの状態が \(shown) で、\(busy) でない" }
    }
    return nil
  }

  private static func target(of request: FakeReviewRequest) -> String? {
    switch request {
    case .write(.addThread), .write(.updateComment), .write(.deleteComment): nil
    case .reply(let reply): reply.thread
    case .write(.setResolved(let thread, _)): thread
    case .write(.submit): "submit"
    }
  }
}
