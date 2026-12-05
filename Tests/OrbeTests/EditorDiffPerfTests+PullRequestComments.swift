import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// PR の diff のコメントの入力欄（返信欄と編集の欄）への打鍵の計測。
extension EditorDiffPerfTests {
  /// PR の diff の、本物のスレッドの絵の入力欄への打鍵 1 回の main の仕事——キーの出来事を受けてから、面の編集係・入力欄・
  /// スレッドの絵・コメントの層・PR ごとの書きかけの配り先が戻るまでの main のスレッドの CPU 時間。1MB の Swift の変更が
  /// 数十か所の PR の diff（インライン）で、Markdown 入りのコメント 3 件のスレッドの返信欄と、「編集」を押して出した編集の欄に、
  /// 字と Enter（欄の行の数を変える）を打って測る。どちらも p99 1ms 以下。欄の最初の打鍵は、返信欄では書きかけを作る 1 回を
  /// 含むので、どちらの欄でも `pr comment keystroke-main` から外して参考に別に出す。
  func testTypingInAPullRequestCommentField() throws {
    let warm = try openEditor("warm\n")
    warm.document.surface.responder.keyDown(with: .key("/", []))
    warm.window.orderOut(nil)
    let opened = try openCommentedPullRequestDiff()
    defer {
      opened.tab.group.editor.closeDiff(on: .pullRequest)
      opened.window.orderOut(nil)
      opened.window.contentView = nil
    }
    let surface = try XCTUnwrap(opened.diff.newSurface)
    let zone = try XCTUnwrap(opened.diff.comments?.zone(thread: "thread"))
    pumpMain(until: { !zone.isTypesetting }, "スレッドの本文を組み終える")
    surface.reveal(zone, from: 0, to: zone.pictureHeight, policy: .minimal)
    opened.window.makeFirstResponder(surface.responder)
    surface.focus(zone.composer.field)
    typeKeys(on: surface, "1MB pr diff reply field")
    XCTAssertEqual(zone.composer.text, Self.typed.joined(), "前提: 打った字が返信欄に入る")

    zone.zone(.pressed(PrCommentControl.edit(comment: "comment-1")))
    let editor = try XCTUnwrap(zone.editors["comment-1"]?.composer)
    XCTAssertTrue(editor.isPrimary, "前提: 編集の欄に焦点が入る")
    typeKeys(on: surface, "1MB pr diff edit field")
    XCTAssertTrue(editor.text.contains(Self.typed.joined()), "前提: 打った字が編集の欄に入る")
  }

  /// 打つキーの列——字と、Enter（欄の行の数を変える）。
  private static let typed =
    Array("let value = compute(offset) ok").map(String.init) + ["\n", "x", "\n"]

  /// 面 `surface` の主の入力欄に `typed` を打ち、打鍵ごとの main のスレッドの CPU 時間を、場面の名前 `name` で出して、
  /// p99 1ms 以下を確かめる（最初の打鍵は外して、参考に別に出す）。
  private func typeKeys(on surface: any TextSurface, _ name: String) {
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    var cpu: [Double] = []
    for key in Self.typed {
      let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
      surface.responder.keyDown(with: .key(key == "\n" ? "\r" : key, []))
      cpu.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6)
      RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    let steady = Array(cpu.dropFirst())
    print("PERF", name, "pr comment first-keystroke-main (参考)", String(format: "%.3f", cpu[0]))
    reportPerf(name, "pr comment keystroke-main", steady, digits: 3)
    let sorted = steady.sorted()
    XCTAssertLessThanOrEqual(
      sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.99))], 1,
      "\(name): 打鍵 1 回の main のスレッドの CPU 時間の p99")
  }

  /// 開いた PR の diff と、そのタブと窓。
  private struct OpenedPullRequestDiff {
    let diff: EditorDiff
    let tab: TerminalTab
    let window: NSWindow
  }

  /// 1MB の Swift の、1000 行ごとの書き換えをコミットした PR の diff を、差し替えの GitHub（スレッド 1 つ。id は `thread`）で
  /// 開き、並びとコメントの層が揃うまで待つ。スレッドは、最初の変更の行に付く。
  private func openCommentedPullRequestDiff() throws -> OpenedPullRequestDiff {
    let source = EditorTypingPerfTests.swiftSource(bytes: 1_000_000)
    let changed = source.components(separatedBy: "\n").enumerated()
      .map { $0 % 1000 == 3 ? $1 + " // changed" : $1 }.joined(separator: "\n")
    let repo = try TempGitRepo()
    try repo.write("big.swift", source)
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "big"]).isSuccess)
    let base = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    try repo.write("big.swift", changed)
    XCTAssertTrue(repo.git(["commit", "-qam", "change"]).isSuccess)
    let head = repo.head()
    let content = GitHubPullRequestContent(
      nodeID: "PR_7", number: 7, title: "題", url: "https://github.com/me/r/pull/7", isDraft: false,
      state: .open, body: "", author: "me", baseRefName: "main", headRefName: "feat",
      baseCommit: base, headCommit: head, commitCount: 1, commits: [],
      files: [.init(path: "big.swift", change: .modified, isViewed: false)])
    let review = GitHubPullRequestReview(
      viewerIsAuthor: false, headCommit: head, pendingReview: nil, threads: [Self.thread])
    let state = PullRequestState.shared(
      for: PullRequestState.Key(
        commonDir: try repo.open().commonDir,
        id: try XCTUnwrap(GitHubItemID(repo: "me/r", number: 7))),
      source: Self.source(content, review))
    state.attach(repo: try repo.open(), fetchRemote: nil, headRemote: nil)
    _ = BranchPullRequest.shared(for: repo.root, source: state.source)
    let queries = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let tab = TerminalTab.alone(
      cwd: repo.root, editorSurfaces: EditorSurfaces(queriesRoot: queries, language: { .ja }))
    let window = mountEditor(tab, width: 1200, height: 800)
    tab.group.view.editor.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    let diff = try tab.group.editor.openDiff(
      EditorDiff.Key(root: repo.root, path: "big.swift", kind: .pullRequest(state)), keeping: nil)
    tab.group.editor.selectScreen(.pullRequest)
    pumpMain(
      until: {
        diff.content == .ready && diff.placement == .placed && diff.newSurface != nil
          && diff.comments?.isSettled == true && diff.comments?.isCurrentPullRequest == true
          && diff.comments?.zone(thread: "thread") != nil
      }, timeout: 60, "PR の diff の並びとスレッドが出る")
    return OpenedPullRequestDiff(diff: diff, tab: tab, window: window)
  }

  /// 中身 `content` とレビューのやりとり `review` を答え、ブランチの PR を PR #7 と答える、差し替えの出どころ。
  private static func source(
    _ content: GitHubPullRequestContent, _ review: GitHubPullRequestReview
  ) -> PullRequestSource {
    let me = GitHubRepoName(nameWithOwner: "me/r")
    return PullRequestSource(
      branchPullRequests: { _, branch, completion in
        let pullRequest = GitHubBranchPR(
          number: 7, headRefName: "feat", state: "OPEN", baseRefName: "main",
          headRepository: me, url: "https://github.com/me/r/pull/7")
        completion(
          GitHubBranchPullRequests(
            ledger: nil,
            branches: [
              branch: .gitHub(
                GitHubBranchRef(repo: me, branch: branch), pullRequests: .success([pullRequest]))
            ]))
      },
      branchExists: { _, _ in },
      content: { _, completion in completion(.success(content)) },
      setViewed: { _, _, _, _ in },
      review: { _, completion in completion(.success(review)) },
      writeReview: { _, _, _, _, _ in }, reply: { _, _, _, _, _ in },
      results: { _, _ in })
  }

  /// 最初の変更の行（新しい側の行 4）に付いた、Markdown 入りのコメント 3 件のスレッド。2 件目は、自分が編集できるコメント。
  private static var thread: GitHubPullRequestReview.Thread {
    let body = """
      **畳む条件**は `merges(event)` の前に確かめる。

      - 種別が同じ
      - 順序を崩さない

      ```swift
      buffer.append(event)
      ```
      """
    return GitHubPullRequestReview.Thread(
      id: "thread", path: "big.swift", lines: .at(.new, 4), isResolved: false, canReply: true,
      canResolve: true, canUnresolve: false,
      comments: (0..<3).map {
        GitHubPullRequestReview.Comment(
          id: "comment-\($0)", author: "octocat", body: body,
          createdAt: Date(timeIntervalSince1970: Double($0) * 60), isPending: false,
          canEdit: $0 == 1, canDelete: $0 == 1)
      })
  }
}
