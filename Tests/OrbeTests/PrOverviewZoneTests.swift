import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR の概要の絵の区画（`PrOverviewZone`）——説明・チェック一覧の開閉、空説明での非表示、未解決スレッドの場所・表示の
/// 押下と置けない行の GitHub フォールバック、信頼できないログ URL の抑止、区分ごとの層キャッシュ共有、1 分ごとの時刻更新
/// タイマーの開始と後始末。
///
/// 壊れると何が起きるか。説明やチェック一覧が開閉しない・HTML コメントだけの空説明に無意味な開閉ボタンが出る。未解決スレッドの
/// 場所や表示を押しても飛ばない・置けない行で GitHub が開かない。安全でない URL のチェックログを押せる。ホバーのたびに
/// 変わらない区分まで組み直す。非表示や解放の後も 1 分タイマーが動き続ける。
@MainActor
final class PrOverviewZoneTests: OrbeTestCase {
  private struct Fixture {
    let gitHub: PullRequestFakeGitHub
    let state: PullRequestState
    let panel: PrPanel
    let zone: PrOverviewZone
  }

  private func makeFixture(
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
      until: { panel.state?.content != nil && panel.state?.review != nil },
      "前提: PR の中身とレビューが揃う")
    let state = try XCTUnwrap(panel.state)
    let zone = PrOverviewZone(panel: panel, state: state, language: { .ja })
    return Fixture(gitHub: gitHub, state: state, panel: panel, zone: zone)
  }

  private func makeContent(body: String, head: String) -> GitHubPullRequestContent {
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

  private func controls(in picture: ZonePicture) -> [PrOverviewControl] {
    picture.layers.flatMap(\.layer.elements).compactMap { element in
      guard case .button(let button) = element else { return nil }
      return button.id.base as? PrOverviewControl
    }
  }

  private func timer(in zone: PrOverviewZone) -> Timer? {
    Mirror(reflecting: zone).children.first { $0.label == "timer" }?.value as? Timer
  }

  /// 説明とチェック一覧を開閉でき、説明内リンクは `onOpenURL` へ届く。ホバーで変わらない区分の層参照は使い回す。
  func testTogglingDescriptionAndChecksUpdatesPictureAndCachesUnchangedLayers() throws {
    let check = GitHubPullRequestResults.Check(
      name: "build", workflow: "CI", state: .succeeded, url: "https://example.com/1", duration: 12)
    let f = try makeFixture(results: makeResults(checks: [check]))
    var openedURLs: [URL] = []
    f.panel.onOpenURL = { openedURLs.append($0) }
    var redraws = 0
    f.zone.redraw = { redraws += 1 }

    _ = f.zone.picture(width: 900)
    pumpMain(
      until: { f.panel.pullRequestDescription.isConverted(f.state.content?.body ?? "") },
      "前提: 説明の変換が完了する")
    let closed = f.zone.picture(width: 900)
    XCTAssertTrue(controls(in: closed).contains(.description), "説明があれば開閉ボタンが出る")
    XCTAssertTrue(controls(in: closed).contains(.checks), "チェックがあれば開閉ボタンが出る")

    // ホバーは該当区分だけ組み直し、ほかの区分は同じ層参照を返す。
    f.zone.zone(.entered(PrOverviewControl.description))
    let hovered = f.zone.picture(width: 900)
    XCTAssertNotIdentical(hovered.layers[0].layer, closed.layers[0].layer, "ホバーした頭は組み直す")
    XCTAssertIdentical(hovered.layers[1].layer, closed.layers[1].layer, "状態の層は使い回す")
    XCTAssertIdentical(hovered.layers[2].layer, closed.layers[2].layer, "スレッドの層は使い回す")

    // 説明を開くと本文が組まれて高さが増え、説明内のリンクも押せる。
    f.zone.zone(.pressed(PrOverviewControl.description))
    XCTAssertTrue(f.panel.isDescriptionOpen)
    redraws = 0
    _ = f.zone.picture(width: 900)
    pumpMain(until: { redraws > 0 }, "説明の本文を組み終えて再描画する")
    let descOpen = f.zone.picture(width: 900)
    XCTAssertGreaterThan(descOpen.height, closed.height, "説明を開くと高さが増える")
    f.zone.zone(.pressed(PrCommentControl.link(comment: PrOverviewPicture.descriptionID, index: 0)))
    XCTAssertEqual(openedURLs, [URL(string: "https://example.com/doc")!])

    // チェック一覧を開くと高さが増え、閉じれば戻る。
    f.zone.zone(.pressed(PrOverviewControl.checks))
    let checksOpen = f.zone.picture(width: 900)
    XCTAssertTrue(f.panel.isChecksOpen)
    XCTAssertGreaterThan(checksOpen.height, descOpen.height, "チェック一覧を開くと高さが増える")
    f.zone.zone(.pressed(PrOverviewControl.checks))
    XCTAssertEqual(f.zone.picture(width: 900).height, descOpen.height, accuracy: 0.5)
  }

  /// 空の説明と HTML コメント＋空白だけの説明では、「説明を表示」ボタンを出さない。
  func testEmptyOrCommentOnlyDescriptionHidesTheDescriptionToggle() throws {
    for body in ["", "<!-- テンプレートの注記 -->\n   \n"] {
      let f = try makeFixture(body: body)
      _ = f.zone.picture(width: 900)
      if !body.isEmpty {
        pumpMain(
          until: { f.panel.pullRequestDescription.isConverted(body) }, "前提: 説明の空判定が終わる")
      }
      let picture = f.zone.picture(width: 900)
      XCTAssertFalse(
        controls(in: picture).contains(.description), "空の説明では「説明を表示」を出さない: \(body)")
    }
  }

  /// 置ける未解決スレッドは場所と「表示」の両方から reveal へ届き、置けない行は場所が押せず「表示」が GitHub を開く。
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

  /// 許可されないスキームのログ URL はボタンを出さず、許可 URL と「ほか N 件」だけが `onOpenURL` へ届く。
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

  /// `setWatching(true)` で 1 分タイマーを開始し即再描画、`setWatching(false)` でタイマーを止める。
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

  /// 説明を開いたまま本文が書き換わっても、新しい本文を組み終えるまで前の説明を出したままにする。
  func testEditingDescriptionKeepsPreviousBodyUntilNewBodyIsTypeset() throws {
    let f = try makeFixture(body: "最初の説明文")
    var redraws = 0
    f.zone.redraw = { redraws += 1 }
    _ = f.zone.picture(width: 900)
    pumpMain(until: { f.panel.pullRequestDescription.isConverted("最初の説明文") }, "前提: 説明の空判定が終わる")
    f.panel.isDescriptionOpen = true
    redraws = 0
    _ = f.zone.picture(width: 900)
    pumpMain(until: { redraws > 0 }, "前提: 最初の説明を組み終える")
    let before = f.zone.picture(width: 900)
    XCTAssertEqual(before.layers.count, 4, "前提: 頭・説明・状態・スレッドの 4 層がある")

    let head = try XCTUnwrap(f.state.content?.headCommit)
    f.gitHub.content = .success(makeContent(body: "書き換えた説明文", head: head))
    f.state.reload()
    redraws = 0
    let whileTypesetting = f.zone.picture(width: 900)
    XCTExpectFailure("既知の不具合: PrCommentBodies が新本文未組版で nil を返し、組版完了まで前の説明が消える") {
      XCTAssertEqual(whileTypesetting.layers.count, 4, "新しい本文の組版完了前も前の説明を残す")
    }
    pumpMain(until: { redraws > 0 }, "新しい本文を組み終えて再描画する")
    XCTAssertEqual(f.zone.picture(width: 900).layers.count, 4, "組版完了後は 4 層に戻る")
  }

  /// 見せている状態のまま解放されても、1 分ごとのタイマーが RunLoop に残留しない。
  func testDeinitializingWhileWatchingInvalidatesTheMinuteTimer() throws {
    let f = try makeFixture(body: "")
    var leaked: Timer?
    do {
      let zone = PrOverviewZone(panel: f.panel, state: f.state, language: { .ja })
      zone.setWatching(true)
      leaked = timer(in: zone)
    }
    let active = try XCTUnwrap(leaked)
    addTeardownBlock { @MainActor in active.invalidate() }
    XCTExpectFailure("既知の不具合: PrOverviewZone に deinit がなく、setWatching(false) を経ない解放でタイマーが残留する") {
      XCTAssertFalse(active.isValid, "解放時にタイマーが invalidate される")
    }
  }
}
