import XCTest

@testable import Orbe

@MainActor
final class PrPanelTextTests: OrbeTestCase {
  private let l10n = LocalizationStore(language: .ja)

  func testTheDriftBandOmitsTheZeroSideAndJoinsBoth() {
    let unpushed = l10n.format(.editorPrUnpushed, 2)
    let unfetched = l10n.format(.editorPrUnfetched, 3)
    XCTAssertEqual(PrPanelText.drift(.diverged(ahead: 2, behind: 0), l10n), unpushed)
    XCTAssertEqual(PrPanelText.drift(.diverged(ahead: 0, behind: 3), l10n), unfetched)
    XCTAssertEqual(
      PrPanelText.drift(.diverged(ahead: 2, behind: 3), l10n), unpushed + "・" + unfetched)
  }

  func testAnEmptyReasonSaysWhetherTheReadOrTheWriteFailed() {
    XCTAssertEqual(
      PrPanelText.contentFailure(.reason(""), l10n), l10n.string(.editorPrFailedRead))
    XCTAssertEqual(
      PrPanelText.viewedFailure(.reason(""), l10n), l10n.string(.editorPrFailedWrite))
    XCTAssertEqual(PrPanelText.viewedFailure(.reason("denied"), l10n), "denied")
  }

  func testATimedOutReviewWriteSaysItMayHaveReachedGitHub() {
    XCTAssertEqual(
      PrPanelText.writeFailure(.timedOut, .ja), l10n.string(.editorPrWriteTimedOut))
    XCTAssertEqual(
      PrPanelText.writeFailure(.reason(""), .ja), l10n.string(.editorPrFailedWrite))
  }
}
