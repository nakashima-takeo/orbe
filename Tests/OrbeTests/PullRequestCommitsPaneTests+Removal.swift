import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// GitHub が返すコミット列は新しい側から上限までで、総数がそれを超えると古い側が列から外れる。表示中の PR コミットが
/// 列から外れたとき、PR の範囲（マージ基点から先頭まで）に残っていれば開いたままにし、範囲から外れたと確かめたときだけ閉じる。
extension PullRequestCommitsPaneTests {
  /// 総数が列を超える PR で、列から押し出されただけの表示中コミットは開いたまま、履歴の書き換えで範囲から外れたら閉じて
  /// 新しい先頭を開く。その間も概要の一覧は作り直さない。コミットが 0 件になれば、開いていたコミットを閉じて空表示へ移る。
  func testPushedOutPullRequestCommitStaysOpenAndOutOfRangeCommitCloses() throws {
    let repo = try TempGitRepo()
    let base = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    let c1 = try commitFile(repo, path: "a.txt", content: "1\n", message: "c1")
    let c2 = try commitFile(repo, path: "b.txt", content: "2\n", message: "c2")
    gitHub.base = base
    gitHub.head = c2
    gitHub.files = ["a.txt", "b.txt"]
    gitHub.commits = [.init(oid: c1, headline: "c1"), .init(oid: c2, headline: "c2")]

    let hosted = host(repo)
    let pane = hosted.pane
    let editor = hosted.tab.group.editor
    let state = try XCTUnwrap(hosted.panel.state)
    hosted.panel.onSelectTab(.commits)
    pumpMain(
      until: { editor.commitOid(in: .pullRequestCommit) != nil && state.diffEnds != nil },
      "前提: コミットタブで先頭コミットが開く")
    pane.openCommitList(oid: c1, origin: .pullRequest(state), opening: .browse)
    pumpMain(
      until: {
        editor.commitOid(in: .pullRequestCommit) == c1
          && pane.diffList?.files.map(\.path) == ["a.txt"]
      }, "前提: c1 が開いている")
    let overview = try XCTUnwrap(editor.heldDiffList(in: .pullRequest)?.list)

    // c1 が列から押し出されるが、PR の範囲には残る。
    let c3 = try commitFile(repo, path: "c.txt", content: "3\n", message: "c3")
    gitHub.head = c3
    gitHub.files = ["a.txt", "b.txt", "c.txt"]
    gitHub.commits = [.init(oid: c2, headline: "c2"), .init(oid: c3, headline: "c3")]
    gitHub.commitCount = 3
    state.reload()
    pumpMain(
      until: {
        state.diffEnds?.head == c3 && !hosted.panel.commitTree.commits.contains { $0.oid == c1 }
      },
      "前提: c1 が列から外れ、新しい両端が揃う")
    try waitForRangeChecks(state, c1, expected: true)
    XCTAssertEqual(editor.commitOid(in: .pullRequestCommit), c1, "範囲に残るコミットは列から外れても閉じない")
    XCTAssertEqual(pane.diffList?.files.map(\.path), ["a.txt"])

    // 履歴を書き換え、c1 が PR の範囲から外れる。
    XCTAssertTrue(repo.git(["reset", "-q", "--hard", base]).isSuccess)
    _ = try commitFile(repo, path: "d.txt", content: "4\n", message: "d1")
    let d2 = try commitFile(repo, path: "e.txt", content: "5\n", message: "d2")
    gitHub.head = d2
    gitHub.files = ["d.txt", "e.txt"]
    gitHub.commits = [.init(oid: d2, headline: "d2")]
    gitHub.commitCount = 2
    state.reload()
    pumpMain(
      until: {
        let shown = editor.commitOid(in: .pullRequestCommit)
        return shown != nil && shown != c1
      }, "範囲から外れたと確かめたら c1 を閉じ、新しい先頭を開く")
    XCTAssertEqual(editor.commitOid(in: .pullRequestCommit), d2)
    XCTAssertTrue(editor.heldDiffList(in: .pullRequest)?.list === overview, "概要の一覧は作り直さない")

    // コミットが 0 件になる。総数も 0 なので、PR の範囲を git に問わずに閉じる。
    (gitHub.commits, gitHub.commitCount) = ([], nil)
    state.reload()
    pumpMain(
      until: {
        hosted.panel.commitTree.commits.isEmpty && hosted.panel.listState == .none
          && pane.diffList == nil && !pane.pullRequestNoticeHost.isHidden
      }, "0 件になれば d2 を閉じて案内を出す")
  }

  /// pane が始めた PR の範囲の確認より後に、同じ確認を 2 回続けて問い、その答えが届くまで待つ（pane の答えが先に届く）。
  private func waitForRangeChecks(_ state: PullRequestState, _ oid: String, expected: Bool) throws {
    let ends = try XCTUnwrap(state.diffEnds)
    let repo = try XCTUnwrap(state.repo)
    var answers: [Bool?] = []
    repo.isCommitInRange(oid, after: ends.mergeBase, upTo: ends.head) { first in
      answers.append(first)
      repo.isCommitInRange(oid, after: ends.mergeBase, upTo: ends.head) { answers.append($0) }
    }
    pumpMain(until: { answers.count == 2 }, "PR の範囲の確認が済む")
    XCTAssertEqual(answers, [expected, expected], "前提: 範囲の確認の答え")
    nextTurn()
  }
}
