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
      until: { panel.state?.content != nil && panel.state?.review != nil },
      "前提: PR の中身とレビューが揃う")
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

  /// 説明とチェック一覧を開閉でき、説明内リンクは `onOpenURL` へ届く。ホバーで変わらない区分の層参照は使い回す。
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

  /// 空・空白だけの説明は最初から「説明を表示」を出さない。HTML コメント＋空白だけの説明は、開いて組み終えたところで空と
  /// 分かってボタンが消え枠も閉じ、本文が非空へ書き換わればボタンが戻る。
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
    pumpMain(until: { redraws > 0 }, "HTML コメントだけの説明を組み終える")
    let afterTypeset = f.zone.picture(width: 900)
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
}

extension PrOverviewZoneTests {
  /// 説明を開いたまま本文が書き換わっても、新しい本文を組み終えるまで前の説明の層と本文を出したままにし、組み終えたら新しい
  /// 層と本文へ差し替える。
  func testEditingDescriptionKeepsPreviousBodyUntilNewBodyIsTypeset() throws {
    let f = try makeFixture(body: "最初の説明文")
    var redraws = 0
    f.zone.redraw = { redraws += 1 }
    f.zone.setWatching(true)
    f.panel.isDescriptionOpen = true
    redraws = 0
    _ = f.zone.picture(width: 900)
    pumpMain(until: { redraws > 0 }, "前提: 最初の説明を組み終える")
    let before = f.zone.picture(width: 900)
    XCTAssertEqual(before.layers.count, 4, "前提: 頭・説明・状態・スレッドの 4 層がある")
    XCTAssertEqual(
      before.layers[1].layer.texts.map(\.typeset.content.string), ["最初の説明文"])
    XCTAssertTrue(f.zone.isDescriptionSettled)

    let head = try XCTUnwrap(f.state.content?.headCommit)
    f.gitHub.content = .success(makeContent(body: "書き換えた説明文", head: head))
    f.state.reload()
    pumpMain(until: { f.state.content?.body == "書き換えた説明文" }, "前提: PR の本文が書き換わる")
    redraws = 0
    let whileTypesetting = f.zone.picture(width: 900)
    XCTAssertEqual(whileTypesetting.layers.count, 4, "新しい本文の組版完了前も前の説明を残す")
    XCTAssertIdentical(
      whileTypesetting.layers[1].layer, before.layers[1].layer, "組版中は前の説明の層参照を保つ")
    XCTAssertEqual(
      whileTypesetting.layers[1].layer.texts.map(\.typeset.content.string), ["最初の説明文"])
    XCTAssertFalse(f.zone.isDescriptionSettled, "新しい本文の組版中は settled でない")

    pumpMain(until: { redraws > 0 }, "新しい本文を組み終えて再描画する")
    let after = f.zone.picture(width: 900)
    XCTAssertEqual(after.layers.count, 4, "組版完了後は 4 層に戻る")
    XCTAssertNotIdentical(after.layers[1].layer, before.layers[1].layer, "組版完了後は新しい説明層へ差し替わる")
    XCTAssertEqual(
      after.layers[1].layer.texts.map(\.typeset.content.string), ["書き換えた説明文"])
    XCTAssertTrue(f.zone.isDescriptionSettled)
  }

  /// `setWatching(false)` の間は、状態の変化でも説明の組版完了でも再描画を発火しない。
  func testNotWatchingSuppressesObservationAndBodyTypesetRedraws() throws {
    let f = try makeFixture(body: "非表示中に組版される説明文")
    var redraws = 0
    f.zone.redraw = { redraws += 1 }
    f.zone.setWatching(true)
    _ = f.zone.picture(width: 900)

    f.zone.setWatching(false)
    redraws = 0
    f.panel.isChecksOpen = true
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    XCTAssertEqual(redraws, 0, "観測停止中は状態変化で再描画しない")

    f.panel.isDescriptionOpen = true
    _ = f.zone.picture(width: 900)
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    XCTAssertEqual(redraws, 0, "観測停止中は説明の組版完了でも再描画しない")

    f.zone.setWatching(true)
    XCTAssertEqual(redraws, 1, "観測を再開すると再描画する")
    _ = f.zone.picture(width: 900)
    redraws = 0
    f.panel.isChecksOpen.toggle()
    pumpMain(until: { redraws > 0 }, "観測再開後は状態変化で再び再描画する")
  }

  /// PR 概要の題にはデザインシステムの負の字間（`editorPrOverviewTitleTracking`）が適用される。
  func testOverviewTitleAppliesNegativeTracking() throws {
    let f = try makeFixture()
    let picture = f.zone.picture(width: 900)
    let title = try XCTUnwrap(
      picture.layers[0].layer.texts.first { $0.id == AnyHashable("title") }, "題の選べる文がある")
    XCTAssertEqual(
      title.typeset.content.styles.first?.kern, Theme.Typography.editorPrOverviewTitleTracking)
    let untracked = ZoneTextLayout.typeset(
      ZoneStyledText([
        (
          title.typeset.content.string,
          ZoneTextStyle(
            font: Theme.Typography.editorPrOverviewTitle, color: Theme.Color.textPrimary)
        )
      ]),
      width: PrOverviewPicture.contentWidth(900))
    let trackedWidth = try XCTUnwrap(title.typeset.lines.first?.width)
    let untrackedWidth = try XCTUnwrap(untracked.lines.first?.width)
    XCTAssertLessThan(trackedWidth, untrackedWidth, "負の字間で題の行幅が詰まる")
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
    XCTAssertFalse(active.isValid, "解放時にタイマーが invalidate される")
  }
}
