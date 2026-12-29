import OrbeTestSupport
import XCTest

@testable import Orbe

extension PrPanelTests {
  private func cardKinds(reviewIsOpen: Bool = false) -> [PrFailureCard.Kind] {
    cards(reviewIsOpen: reviewIsOpen).map(\.kind)
  }

  private func cards(reviewIsOpen: Bool = false) -> [PrFailureCard] {
    PrFailureCards.cards(
      of: panel.pullRequest, reviewIsOpen: reviewIsOpen, LocalizationStore(language: .ja))
  }

  private func waitForReadFailures(_ reason: GitHubFailure, _ message: String) {
    let state = panel.state
    pumpMain(
      until: {
        state?.contentFailure == reason && state?.reviewFailure == reason
          && self.panel.pullRequest.lookupFailure == .failed(reason)
      }, message)
  }

  func testReadingFailuresShowOneCardThatStaysClosedUntilAReloadIsAsked() throws {
    let state = try reviewed()
    readFailure = .unreachable
    panel.refresh()
    waitForReadFailures(.unreachable, "前提: 3 つの読みが失敗する")
    XCTAssertEqual(cardKinds(), [.reading], "読みの失敗が 3 つでも札は 1 枚")

    try XCTUnwrap(cards().first).dismiss()
    XCTAssertEqual(cardKinds(), [], "× で閉じる")
    readFailure = .rateLimited
    panel.pullRequest.reload()
    state.reload()
    waitForReadFailures(.rateLimited, "前提: 自動の読み直しも失敗する")
    XCTAssertEqual(cardKinds(), [], "自動の読み直しの失敗では出直さない")

    readFailure = .unreachable
    panel.refresh()
    waitForReadFailures(.unreachable, "前提: 頼んだ再読込が失敗する")
    XCTAssertEqual(cardKinds(), [.reading], "頼んだ再読込が失敗すれば出る")

    readFailure = nil
    panel.refresh()
    pumpMain(
      until: {
        state.contentFailure == nil && state.reviewFailure == nil
          && self.panel.pullRequest.lookupFailure == nil
      }, "読めるようになる")
    XCTAssertEqual(cardKinds(), [], "閉じていなくても消える")
  }

  func testAResultsReadFailureAloneShowsTheReadingCard() throws {
    resultsReadFailure = .unreachable
    let state = try reviewed()
    pumpMain(until: { state.resultsFailure != nil }, "前提: 結果の読みが失敗する")
    XCTAssertNil(state.contentFailure, "前提: 中身は読める")
    XCTAssertNil(state.reviewFailure, "前提: レビューのやりとりは読める")
    XCTAssertNil(panel.pullRequest.lookupFailure, "前提: 今のブランチの PR は引ける")

    XCTAssertEqual(cardKinds(), [.reading])
  }

  func testTheReadingCardStaysClosedUntilEveryReadSucceeds() throws {
    let state = try reviewed()
    reviewReadFailure = .unreachable
    state.reload()
    pumpMain(until: { state.reviewFailure != nil }, "前提: レビューのやりとりの読みだけが失敗する")
    XCTAssertNil(state.contentFailure, "前提: 中身は読める")
    try XCTUnwrap(cards().first).dismiss()
    XCTAssertEqual(cardKinds(), [], "× で閉じる")

    readFailure = .rateLimited
    state.reload()
    pumpMain(until: { state.contentFailure != nil }, "前提: 中身の読みが初めて失敗する")
    XCTAssertEqual(cardKinds(), [], "別の読みが初めて失敗しても出直さない")

    readFailure = nil
    reviewReadFailure = nil
    state.reload()
    pumpMain(
      until: { state.contentFailure == nil && state.reviewFailure == nil }, "前提: どの読みも通る")
    reviewReadFailure = .unreachable
    state.reload()
    pumpMain(until: { state.reviewFailure != nil }, "前提: また読みが失敗する")
    XCTAssertEqual(cardKinds(), [.reading], "読めた後の失敗は、再読込を頼まなくても出る")
  }

  func testTheReadingCardComesBackAfterThePullRequestChangesAndReturns() throws {
    let first = try reviewed()
    reviewReadFailure = .unreachable
    let switchTo = { (number: Int, message: String) in
      self.number = number
      self.panel.pullRequest.reload()
      pumpMain(
        until: {
          self.panel.state.map { $0.key.id.number == number && $0.reviewFailure != nil } ?? false
        }, message)
    }
    switchTo(10, "前提: 別の PR へ移り、その PR の読みも失敗する")
    let second = try XCTUnwrap(panel.state)
    switchTo(9, "前提: 元の PR へ戻り、読みが失敗する")
    XCTAssertTrue(panel.state === first)
    try XCTUnwrap(cards().first).dismiss()
    XCTAssertEqual(cardKinds(), [], "前提: × で閉じる")

    switchTo(10, "前提: 読みが失敗したままの別の PR へ移る")
    XCTAssertTrue(panel.state === second)
    switchTo(9, "前提: 元の PR へ戻る")
    XCTAssertEqual(cardKinds(), [.reading], "元の PR へ戻ると、読めていない札はまた出る")
  }

  func testAViewedFailureCardOutlivesReadsUntilItIsClosed() throws {
    let state = try reviewed()
    viewedFailure = .rateLimited
    panel.toggleViewed("README.md")
    pumpMain(until: { state.viewedFailure != nil }, "前提: 確認済みの書き込みが失敗する")
    XCTAssertEqual(cardKinds(), [.viewed])

    readFailure = .unreachable
    state.reload()
    pumpMain(
      until: { state.contentFailure != nil && state.reviewFailure != nil }, "前提: 読みが失敗する")
    readFailure = nil
    state.reload()
    pumpMain(
      until: { state.contentFailure == nil && state.reviewFailure == nil }, "前提: 読みが通る")
    XCTAssertEqual(cardKinds(), [.viewed], "読みが通っても残る")
    try XCTUnwrap(cards().first).dismiss()
    XCTAssertEqual(cardKinds(), [], "× で消える")

    panel.toggleViewed("README.md")
    pumpMain(until: { state.viewedFailure != nil }, "もう一度の書き込みも失敗する")
    XCTAssertEqual(cardKinds(), [.viewed], "また出る")
  }

  func testASubmissionFailureShowsInTheOpenPopupOrElseAsACard() throws {
    let state = try reviewed()
    let popup = EditorPopup()
    let review = PrReviewPopup(pullRequest: panel.pullRequest, popup: popup)
    state.reviewDraft.body = "見ました"
    reviewFailure = .unreachable
    review.requestOpen()
    XCTAssertTrue(review.submit(), "前提: 送れる")
    pumpMain(until: { state.submissionFailure != nil }, "前提: 送信が失敗する")
    XCTAssertTrue(review.isOpen, "開いたまま")
    XCTAssertEqual(cardKinds(reviewIsOpen: review.isOpen), [], "開いている間は札に出さない")
    popup.close(.escape)
    XCTAssertNotNil(state.submissionFailure, "閉じても消えない")
    XCTAssertEqual(cardKinds(reviewIsOpen: review.isOpen), [.submission], "閉じると札に出る")
    try XCTUnwrap(cards().first { $0.kind == .submission }).dismiss()
    XCTAssertNil(state.submissionFailure, "× で消える")

    review.requestOpen()
    holdsReviewWrites = true
    XCTAssertTrue(review.submit(), "前提: 送れる")
    popup.close(.escape)
    for answer in heldReviewWrites { answer() }
    pumpMain(until: { state.submissionFailure != nil }, "前提: 閉じた後に送信が失敗する")
    XCTAssertEqual(cardKinds(reviewIsOpen: review.isOpen), [.submission], "閉じていれば札に出る")
    review.requestOpen()
    XCTAssertEqual(cardKinds(reviewIsOpen: review.isOpen), [], "開くと札からは消える")
    popup.close(.escape)
    XCTAssertEqual(cardKinds(reviewIsOpen: review.isOpen), [.submission], "閉じると札に戻る")
  }
}
