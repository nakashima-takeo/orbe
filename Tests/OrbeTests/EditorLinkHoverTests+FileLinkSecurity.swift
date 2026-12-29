import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorLinkHoverTests {
  func testDifferentWorktreeTextFileRequiresConfirmationInOrbe() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let repoA = try TempGitRepo()
    let repoB = try TempGitRepo()
    let linkedDir = TestScratch.caseDir.appendingPathComponent("linked-wt", isDirectory: true)
    XCTAssertTrue(
      repoA.git(["worktree", "add", "-q", "-b", "linked", linkedDir.path]).isSuccess,
      "前提: 同一リポジトリの linked worktree を作れる")
    let nested = URL(fileURLWithPath: repoA.root).appendingPathComponent(
      "nested", isDirectory: true)
    let plainDir = TestScratch.caseDir.appendingPathComponent("plain-outside", isDirectory: true)
    try FileManager.default.createDirectory(
      at: nested.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)

    let sameFile = URL(fileURLWithPath: repoA.root).appendingPathComponent("same.txt")
    let plainFile = plainDir.appendingPathComponent("plain.txt")
    let linkedFile = linkedDir.appendingPathComponent("linked.txt")
    let nestedFile = nested.appendingPathComponent("sub.txt")
    let extFile = URL(fileURLWithPath: repoB.root).appendingPathComponent("ext.txt")
    for (file, body) in [
      (sameFile, "a1\na2\n"), (plainFile, "p1\np2\n"), (linkedFile, "l1\nl2\n"),
      (nestedFile, "n1\nn2\n"), (extFile, "e1\ne2\n"),
    ] {
      try body.write(to: file, atomically: true, encoding: .utf8)
    }

    let fx = makeBareEditorPane(root: repoA.root, language: .ja)
    fx.pane.openLink("file://\(sameFile.path)")
    XCTAssertNil(fx.window.attachedSheet, "連の根が属する worktree 内は確認なしで即開く")
    XCTAssertEqual(fx.group.editor.activeURL, sameFile.resolvingSymlinksInPath())

    fx.pane.openLink("file://\(plainFile.path)")
    XCTAssertNil(fx.window.attachedSheet, ".git を持たない通常ディレクトリは確認なしで即開く")
    XCTAssertEqual(fx.group.editor.activeURL, plainFile.resolvingSymlinksInPath())

    fx.pane.openLink("file://\(sameFile.path)")
    for target in [linkedFile, nestedFile, extFile] {
      try assertExternalGitConfirmation(target, baseline: sameFile, on: fx)
      fx.pane.openLink("file://\(sameFile.path)")
    }

    let nonGitFx = makeBareEditorPane(root: plainDir.path, language: .ja)
    nonGitFx.pane.openLink("file://\(plainFile.path)")
    try assertExternalGitConfirmation(extFile, baseline: plainFile, on: nonGitFx)
  }

  func testPullRequestDiffBodyExcludesFileURLAndKeepsWebLink() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let repo = try TempGitRepo()
    try repo.write("a.txt", "init\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "init"]).isSuccess)
    let parent = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    let webURL = "https://example.com/pr"
    let fileURL = "file://\(repo.root)/a.txt"
    try repo.write("a.txt", "see \(webURL)\nsee \(fileURL)\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "links"]).isSuccess)
    let commit = repo.head()

    let root = GitWorktreeRoot.root(of: repo.root)
    _ = BranchPullRequest.shared(
      for: root, source: Self.pullRequestDiffSource(base: parent, head: commit))

    let fx = makeBareEditorPane(root: root)
    pumpMain(until: { fx.pane.pullRequest.state != nil }, "worktree の今の PR が定まる")
    let prState = try XCTUnwrap(fx.pane.pullRequest.state)
    XCTAssertEqual(EditorDiff.Kind.pullRequest(prState).screen, .pullRequest)
    let prKey = EditorDiff.Key(
      root: root, path: "a.txt",
      kind: .commit(
        EditorDiff.CommitDiff(
          oid: commit, parent: parent, originalPath: nil, origin: .pullRequest(prState))))
    let diff = try fx.group.editor.openDiff(prKey)
    fx.group.editor.selectScreen(.pullRequest)
    pumpMain(until: { fx.pane.diff === diff && diff.isCaughtUp }, "PR コミット差分が組まれる")
    flush(fx.window)

    let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
    let webWin = try findWindowPoint(for: webURL, in: surface, row: 0, window: fx.window)
    try sendCommandHover(at: webWin, in: surface, window: fx.window)
    XCTAssertEqual(visibleHoverText(fx.pane), webURL, "対の陽性: PR diff でも https:// は ⌘ ホバーに出る")

    let row1Y =
      surface.topInset + CGFloat(surface.rows.y(ofLine: 1) - surface.scrollPosition.y)
      + surface.config.lineHeight / 2
    let startX = surface.surfaceLayout.column + 2
    var fileTextPoint: CGPoint?
    for step in 0..<80 {
      let candidate = CGPoint(x: startX + CGFloat(step) * 6, y: row1Y)
      if step >= 8, fileTextPoint == nil, surface.character(at: candidate) != nil {
        fileTextPoint = candidate
      }
      XCTAssertNil(surface.link(at: candidate), "PR diff 本文の file:// はリンク化しない")
    }
    let onFileText = try XCTUnwrap(fileTextPoint, "前提: 2 行目の file:// 本文上に文字が存在する")
    let origin = surface.place?.origin(of: surface) ?? .zero
    let fileWin = surface.placeView.convert(
      CGPoint(x: onFileText.x + origin.x, y: onFileText.y + origin.y), to: nil)
    try sendCommandHover(at: fileWin, in: surface, window: fx.window)
    XCTAssertNil(visibleHoverText(fx.pane), "PR diff 本文の file:// へ ⌘ ホバーしてもプレビューが出ない")
    try sendCommandClick(at: fileWin, in: surface, window: fx.window)
    XCTAssertEqual(fx.group.editor.screen, .pullRequest, "PR diff 本文の file:// を ⌘ クリックしても遷移しない")
    XCTAssertNil(fx.group.editor.activeURL, "PR diff 本文の file:// を ⌘ クリックしても開かない")
  }
}

extension EditorLinkHoverTests {
  private static func pullRequestDiffSource(base: String, head: String) -> PullRequestSource {
    let me = GitHubRepoName(nameWithOwner: "me/r")
    let ref = GitHubBranchRef(repo: me, branch: "feat")
    let pr = GitHubBranchPR(
      number: 7, headRefName: "feat", state: "OPEN", baseRefName: "main",
      headRepository: me, url: "https://github.com/me/r/pull/7")
    let content = GitHubPullRequestContent(
      nodeID: "PR_7", number: 7, title: "links", url: "https://github.com/me/r/pull/7",
      isDraft: false, state: .open, body: "", author: "me", baseRefName: "main",
      headRefName: "feat", baseCommit: base, headCommit: head, commitCount: 1,
      commits: [.init(oid: head, headline: "links")],
      files: [.init(path: "a.txt", change: .modified, isViewed: false)])
    let review = GitHubPullRequestReview(
      viewerIsAuthor: false, headCommit: head, pendingReview: nil, threads: [])
    return PullRequestSource(
      branchPullRequests: { [ref, pr] _, branch, completion in
        let branches: [String: GitHubBranchPullRequests.Branch] =
          branch == "feat" ? ["feat": .gitHub(ref, pullRequests: .success([pr]))] : [:]
        completion(GitHubBranchPullRequests(ledger: nil, branches: branches))
      },
      branchExists: { _, _ in },
      content: { [content] _, completion in completion(.success(content)) },
      setViewed: { _, _, _, _ in },
      review: { [review] _, completion in completion(.success(review)) },
      writeReview: { _, _, _, _, _ in },
      reply: { _, _, _, _, _ in },
      results: { _, _ in })
  }

  private func assertExternalGitConfirmation(
    _ target: URL, baseline: URL, on fx: BarePaneFixture,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let resolved = try XCTUnwrap(realpath(target.path, nil), file: file, line: line)
    defer { free(resolved) }
    let resolvedPath = String(cString: resolved)

    fx.pane.openLink("file://\(target.path)#L2")
    let cancelled = try dismissAlertSheet(
      on: fx.window, context: "cancel \(target.lastPathComponent)")
    XCTAssertTrue(
      cancelled.labels.contains(L10n.string(.linkConfirmTitleEditor, .ja)), file: file, line: line)
    XCTAssertTrue(
      cancelled.labels.contains(L10n.string(.linkConfirmMessageExternalGitRepo, .ja)),
      "別リポジトリの設定で git が実行される旨の説明文が出る: \(cancelled.labels)", file: file, line: line)
    XCTAssertEqual(
      cancelled.targetText, resolvedPath, "確認シートの対象欄は #L2 を含まない実体パス",
      file: file, line: line)
    XCTAssertEqual(
      fx.group.editor.activeURL, baseline.resolvingSymlinksInPath(), "キャンセルで開かない",
      file: file, line: line)

    fx.pane.openLink("file://\(target.path)#L2")
    _ = try dismissAlertSheet(
      on: fx.window, context: "confirm \(target.lastPathComponent)",
      returnCode: .alertSecondButtonReturn)
    let opened = try XCTUnwrap(fx.group.editor.activeDocument, file: file, line: line)
    XCTAssertEqual(
      opened.url, target.resolvingSymlinksInPath(), "承認時のみ Orbe エディター内で開く",
      file: file, line: line)
    XCTAssertEqual(
      opened.surface.selectedRange, NSRange(location: opened.text.lineStart(1), length: 0),
      file: file, line: line)
  }

  private func sendCommandHover(
    at winPoint: NSPoint, in surface: MetalTextSurface, window: OrbeWindowFake
  ) throws {
    window.pointer = winPoint
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .mouseMoved, location: winPoint, modifierFlags: [.command], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
    )
    surface.placeView.mouseMoved(with: event)
  }

  private func sendCommandClick(
    at winPoint: NSPoint, in surface: MetalTextSurface, window: OrbeWindowFake
  ) throws {
    window.pointer = winPoint
    let down = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: winPoint, modifierFlags: [.command], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    )
    let up = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseUp, location: winPoint, modifierFlags: [.command], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    )
    surface.placeView.mouseDown(with: down)
    surface.placeView.mouseUp(with: up)
  }
}
