import XCTest

@testable import Orbe

@MainActor
final class WorktreeRefreshFailureTextTests: OrbeTestCase {
  private let l10n = LocalizationStore(language: .ja)
  private let upstream = GitUpstream(
    short: "origin/stale", ref: "refs/remotes/origin/stale", remote: "origin",
    remoteRef: "refs/heads/stale", track: .counts(ahead: 0, behind: 3))

  func testReasonQuotesGitAndSpeaksOnlyWhereGitIsSilent() {
    XCTAssertEqual(
      reason(.fetch(.reason("fatal: unable to access 'origin'"))),
      "fatal: unable to access 'origin'")
    XCTAssertEqual(
      reason(.fastForward(.reason("fatal: 'stale' is already checked out"))),
      "fatal: 'stale' is already checked out")
    XCTAssertEqual(reason(.fetch(.timedOut)), l10n.string(.gitTimedOut))
    XCTAssertEqual(reason(.fastForward(.timedOut)), l10n.string(.gitTimedOut))
    XCTAssertEqual(
      reason(.fastForward(nil)), "origin/stale と分岐", "分岐のとき git は黙るので Orbe が upstream を名指す")
  }

  private func reason(_ failure: GitRefreshFailure) -> String {
    WorktreeRefreshFailureText.reason(failure, upstream: upstream, l10n)
  }
}
