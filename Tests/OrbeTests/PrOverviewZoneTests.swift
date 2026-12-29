import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class PrOverviewZoneTests: OrbeTestCase {
  struct Fixture {
    let gitHub: PullRequestFakeGitHub
    let state: PullRequestState
    let panel: PrPanel
    let zone: PrOverviewZone
  }

  func makeFixture(
    body: String = "説明の本文 [リンク](https://example.com/doc)",
    results: GitHubPullRequestResults? = nil,
    threads: [GitHubPullRequestReview.Thread] = []
  ) throws -> Fixture {
    let repo = try TempGitRepo()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    let head = repo.head()
    let root = GitWorktreeRoot.root(of: repo.root)
    let gitHub = PullRequestFakeGitHub()
    gitHub.content = .success(makeContent(body: body, head: head))
    gitHub.results = results.map(Result.success) ?? .failure(.reason(""))
    gitHub.review = .success(
      GitHubPullRequestReview(
        viewerIsAuthor: false, headCommit: head, pendingReview: nil, threads: threads))
    let me = GitHubRepoName(nameWithOwner: "o/r")
    let ref = GitHubBranchRef(repo: me, branch: "feat")
    let base = gitHub.source
    let source = PullRequestSource(
      branchPullRequests: { _, branch, completion in
        let pr = GitHubBranchPR(
          number: 131, headRefName: "feat", state: "OPEN", baseRefName: "main",
          headRepository: me, url: "https://github.com/o/r/pull/131")
        completion(
          GitHubBranchPullRequests(
            ledger: nil, branches: [branch: .gitHub(ref, pullRequests: .success([pr]))]))
      },
      branchExists: { _, completion in completion(.success(true)) },
      content: base.content, setViewed: base.setViewed, review: base.review,
      writeReview: base.writeReview, reply: base.reply, results: base.results)
    _ = BranchPullRequest.shared(for: root, source: source)
    let panel = PrPanel(root: root, source: source)
    panel.isTracking = true
    panel.isShown = true
    addTeardownBlock { @MainActor in
      panel.isShown = false
      panel.isTracking = false
    }
    pumpMain(
      until: {
        panel.state?.content != nil && panel.state?.review != nil
          && panel.pullRequest.drift != nil && panel.state?.diffEnds != nil
      },
      "前提: PR の中身・レビュー・ずれ・両端が揃う")
    let state = try XCTUnwrap(panel.state)
    let zone = PrOverviewZone(panel: panel, state: state, language: { .ja })
    addTeardownBlock { @MainActor in zone.setWatching(false) }
    return Fixture(gitHub: gitHub, state: state, panel: panel, zone: zone)
  }

  func makeContent(body: String, head: String) -> GitHubPullRequestContent {
    GitHubPullRequestContent(
      nodeID: "PR_131", number: 131, title: "概要テスト", url: "https://github.com/o/r/pull/131",
      isDraft: false, state: .open, body: body, author: "mio", baseRefName: "main",
      headRefName: "feat", baseCommit: head, headCommit: head, commitCount: 2, commits: [],
      files: [.init(path: "a.swift", change: .modified, isViewed: false)])
  }

  private func makeResults(
    checks: [GitHubPullRequestResults.Check], unreadChecks: Int = 0
  ) -> GitHubPullRequestResults {
    var counts = GitHubPullRequestResults.CheckCounts()
    for check in checks { counts[check.state] += 1 }
    return GitHubPullRequestResults(
      headCommit: "h", decision: nil, opinions: [], unreadOpinions: 0, checkCounts: counts,
      checks: checks, unreadChecks: unreadChecks)
  }

  func controls(in picture: ZonePicture) -> [PrOverviewControl] {
    picture.layers.flatMap(\.layer.elements).compactMap { element in
      guard case .button(let button) = element else { return nil }
      return button.id.base as? PrOverviewControl
    }
  }

  func timer(in zone: PrOverviewZone) -> Timer? {
    Mirror(reflecting: zone).children.first { $0.label == "timer" }?.value as? Timer
  }

  func waitForDescriptionSettled(
    _ zone: PrOverviewZone, redraws: () -> Int, _ message: String,
    file: StaticString = #filePath, line: UInt = #line
  ) -> ZonePicture {
    var seen = 0
    var picture = ZonePicture(height: 0)
    pumpMain(
      until: {
        guard redraws() > seen else { return false }
        seen = redraws()
        picture = zone.picture(width: 900)
        return zone.isDescriptionSettled
      }, message, file: file, line: line)
    return picture
  }

  func testTogglingDescriptionAndChecksUpdatesPictureAndCachesUnchangedLayers() throws {
    let check = GitHubPullRequestResults.Check(
      name: "build", workflow: "CI", state: .succeeded, url: "https://example.com/1", duration: 12)
    let f = try makeFixture(results: makeResults(checks: [check]))
    var openedURLs: [URL] = []
    f.panel.onOpenURL = { openedURLs.append($0) }
    var redraws = 0
    f.zone.redraw = { redraws += 1 }
    f.zone.setWatching(true)

    let closed = f.zone.picture(width: 900)
    XCTAssertTrue(controls(in: closed).contains(.description), "説明があれば開閉ボタンが出る")
    XCTAssertTrue(controls(in: closed).contains(.checks), "チェックがあれば開閉ボタンが出る")

    f.zone.zone(.entered(PrOverviewControl.description))
    let hovered = f.zone.picture(width: 900)
    XCTAssertNotIdentical(hovered.layers[0].layer, closed.layers[0].layer, "ホバーした頭は組み直す")
    XCTAssertIdentical(hovered.layers[1].layer, closed.layers[1].layer, "状態の層は使い回す")
    XCTAssertIdentical(hovered.layers[2].layer, closed.layers[2].layer, "スレッドの層は使い回す")

    f.zone.zone(.pressed(PrOverviewControl.description))
    XCTAssertTrue(f.panel.isDescriptionOpen)
    redraws = 0
    _ = f.zone.picture(width: 900)
    let descOpen = waitForDescriptionSettled(
      f.zone, redraws: { redraws }, "説明の本文を組み終えて再描画する")
    XCTAssertGreaterThan(descOpen.height, closed.height, "説明を開くと高さが増える")
    f.zone.zone(.pressed(PrCommentControl.link(comment: PrOverviewPicture.descriptionID, index: 0)))
    XCTAssertEqual(openedURLs, [URL(string: "https://example.com/doc")!])

    f.zone.zone(.pressed(PrOverviewControl.checks))
    let checksOpen = f.zone.picture(width: 900)
    XCTAssertTrue(f.panel.isChecksOpen)
    XCTAssertGreaterThan(checksOpen.height, descOpen.height, "チェック一覧を開くと高さが増える")
    f.zone.zone(.pressed(PrOverviewControl.checks))
    XCTAssertEqual(f.zone.picture(width: 900).height, descOpen.height, accuracy: 0.5)
  }

  func testEmptyOrCommentOnlyDescriptionHidesTheDescriptionToggle() throws {
    for body in ["", "   \n\t\n"] {
      let f = try makeFixture(body: body)
      let picture = f.zone.picture(width: 900)
      XCTAssertFalse(
        controls(in: picture).contains(.description), "空や空白だけの説明では最初から「説明を表示」を出さない: \(body)")
    }

    let commentOnly = "<!-- テンプレートの注記 -->\n   \n"
    let f = try makeFixture(body: commentOnly)
    var redraws = 0
    f.zone.redraw = { redraws += 1 }
    f.zone.setWatching(true)

    let beforeOpen = f.zone.picture(width: 900)
    XCTAssertTrue(
      controls(in: beforeOpen).contains(.description),
      "HTML コメントだけの説明は開いて組み終えるまで「説明を表示」を出す")

    f.zone.zone(.pressed(PrOverviewControl.description))
    XCTAssertTrue(f.panel.isDescriptionOpen)
    redraws = 0
    _ = f.zone.picture(width: 900)
    let afterTypeset = waitForDescriptionSettled(
      f.zone, redraws: { redraws }, "HTML コメントだけの説明を組み終える")
    XCTAssertFalse(
      controls(in: afterTypeset).contains(.description),
      "開いて空と分かったら「説明を表示」を消す")
    XCTAssertFalse(f.panel.isDescriptionOpen, "空と分かったら開いた枠も閉じる")
    XCTAssertEqual(afterTypeset.layers.count, 3, "説明の層は出さない")
    XCTAssertTrue(f.zone.isDescriptionSettled)

    let head = try XCTUnwrap(f.state.content?.headCommit)
    f.gitHub.content = .success(makeContent(body: "追記した説明文", head: head))
    f.state.reload()
    pumpMain(until: { f.state.content?.body == "追記した説明文" }, "前提: 非空の説明へ書き換わる")
    let restored = f.zone.picture(width: 900)
    XCTAssertTrue(
      controls(in: restored).contains(.description), "本文が非空へ書き換わったら「説明を表示」が戻る")
  }

  func testUnresolvedThreadPlaceAndShowRouteToRevealOrGitHubFallback() throws {
    let placeable = GitHubPullRequestReview.Thread(
      id: "T_ok", path: "a.swift", lines: .at(.new, 10), isResolved: false, canReply: true,
      canResolve: true, canUnresolve: false,
      comments: [
        .init(
          id: "C1", author: "sora", body: "置けるスレッド", createdAt: Date(timeIntervalSince1970: 0),
          isPending: false)
      ])
    let unplaceable = GitHubPullRequestReview.Thread(
      id: "T_out", path: "a.swift", lines: nil, isResolved: false, canReply: true,
      canResolve: true, canUnresolve: false,
      comments: [
        .init(
          id: "C2", author: "sora", body: "置けないスレッド", createdAt: Date(timeIntervalSince1970: 0),
          isPending: false)
      ])
    let f = try makeFixture(threads: [placeable, unplaceable])
    var revealed: [String] = []
    var openedURLs: [URL] = []
    f.panel.onRevealThread = { revealed.append($0.thread) }
    f.panel.onOpenURL = { openedURLs.append($0) }

    let picture = f.zone.picture(width: 900)
    let buttons = Set(controls(in: picture))
    XCTAssertTrue(buttons.contains(.place("T_ok")), "置ける行は場所を押せる")
    XCTAssertTrue(buttons.contains(.show("T_ok")))
    XCTAssertFalse(buttons.contains(.place("T_out")), "置けない行は場所を押せない")
    XCTAssertTrue(buttons.contains(.show("T_out")), "置けない行も「表示」は押せる")

    f.zone.zone(.pressed(PrOverviewControl.place("T_ok")))
    f.zone.zone(.pressed(PrOverviewControl.show("T_ok")))
    XCTAssertEqual(revealed, ["T_ok", "T_ok"], "場所と「表示」は同じ reveal 経路へ届く")
    XCTAssertTrue(openedURLs.isEmpty)

    f.zone.zone(.pressed(PrOverviewControl.show("T_out")))
    XCTAssertEqual(revealed, ["T_ok", "T_ok"])
    XCTAssertEqual(
      openedURLs, [URL(string: "https://github.com/o/r/pull/131")!],
      "置けない行の「表示」は GitHub の PR を開く")
  }

  func testUntrustedCheckLogURLIsNotClickableAndMoreChecksOpensChecksPage() throws {
    let unsafeFailed = GitHubPullRequestResults.Check(
      name: "bad-url", workflow: "CI", state: .failed, url: "javascript:alert(1)", duration: 5)
    let safePassed = GitHubPullRequestResults.Check(
      name: "good-url", workflow: "CI", state: .succeeded,
      url: "https://github.com/o/r/actions/runs/1", duration: 5)
    let f = try makeFixture(
      results: makeResults(checks: [unsafeFailed, safePassed], unreadChecks: 3))
    var openedURLs: [URL] = []
    f.panel.onOpenURL = { openedURLs.append($0) }
    f.panel.isChecksOpen = true

    let buttons = controls(in: f.zone.picture(width: 900))
    XCTAssertFalse(
      buttons.contains {
        if case .log = $0 { true } else { false }
      }, "失敗チェックの URL が不正スキームなら行頭の「ログを表示」を出さない")
    let checkLogs = buttons.compactMap { control -> (Int, URL)? in
      if case .checkLog(let index, let url) = control { (index, url) } else { nil }
    }
    XCTAssertEqual(
      checkLogs.map(\.1), [URL(string: "https://github.com/o/r/actions/runs/1")!],
      "一覧でも安全な URL のチェックだけボタンを出す")

    f.zone.zone(.pressed(PrOverviewControl.checkLog(checkLogs[0].0, checkLogs[0].1)))
    f.zone.zone(.pressed(PrOverviewControl.moreChecks))
    XCTAssertEqual(
      openedURLs,
      [
        URL(string: "https://github.com/o/r/actions/runs/1")!,
        URL(string: "https://github.com/o/r/pull/131/checks")!,
      ])
  }

  func testWatchingStartsAndStopsTheMinuteTimer() throws {
    let f = try makeFixture()
    var redraws = 0
    f.zone.redraw = { redraws += 1 }
    XCTAssertNil(timer(in: f.zone), "見せる前はタイマーを持たない")

    f.zone.setWatching(true)
    let active = try XCTUnwrap(timer(in: f.zone))
    XCTAssertTrue(active.isValid, "見せている間はタイマーが動く")
    XCTAssertEqual(redraws, 1, "見始めた時点で現在時刻へ更新し再描画する")

    f.zone.setWatching(false)
    XCTAssertFalse(active.isValid, "隠したらタイマーを止める")
    XCTAssertNil(timer(in: f.zone))
  }
}
