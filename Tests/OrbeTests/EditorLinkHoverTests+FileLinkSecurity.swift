import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// エディター面の `file://` リンクのセキュリティ境界（外部・入れ子 git リポジトリ配下のテキストに対する
/// Orbe 開き確認シートと、PR 画面の diff 本文における `file://` 非リンク化）を守る。
extension EditorLinkHoverTests {
  /// 外部または入れ子の別 git リポジトリ配下のテキスト `file://` は Orbe 開き確認シートを挟み、承認時のみ開く。
  func testExternalAndNestedGitRepoTextFileRequiresConfirmationInOrbe() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let repoA = try TempGitRepo()
    let repoB = try TempGitRepo()
    let nested = URL(fileURLWithPath: repoA.root).appendingPathComponent(
      "nested", isDirectory: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: nested.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true)

    let sameFile = URL(fileURLWithPath: repoA.root).appendingPathComponent("same.txt")
    let nestedFile = nested.appendingPathComponent("sub.txt")
    let extFile = URL(fileURLWithPath: repoB.root).appendingPathComponent("ext.txt")
    try "a1\na2\n".write(to: sameFile, atomically: true, encoding: .utf8)
    try "n1\nn2\n".write(to: nestedFile, atomically: true, encoding: .utf8)
    try "e1\ne2\n".write(to: extFile, atomically: true, encoding: .utf8)

    let fx = makeBareEditorPane(root: repoA.root, language: .ja)
    fx.pane.openLink("file://\(sameFile.path)")
    XCTAssertNil(fx.window.attachedSheet, "同一リポジトリ内は確認なしで即開く")
    XCTAssertEqual(fx.group.editor.activeURL, sameFile.resolvingSymlinksInPath())

    for target in [nestedFile, extFile] {
      fx.pane.openLink("file://\(target.path)#L2")
      let cancelled = try dismissAlertSheet(
        on: fx.window, context: "cancel \(target.lastPathComponent)")
      XCTAssertTrue(cancelled.labels.contains(L10n.string(.linkConfirmTitleEditor, .ja)))
      XCTAssertTrue(
        cancelled.labels.contains(L10n.format(.linkConfirmMessage, .ja, "Orbe")),
        "Orbe で開く旨を確認する: \(cancelled.labels)")
      XCTAssertEqual(
        fx.group.editor.activeURL, sameFile.resolvingSymlinksInPath(), "キャンセルで開かない")

      fx.pane.openLink("file://\(target.path)#L2")
      _ = try dismissAlertSheet(
        on: fx.window, context: "confirm \(target.lastPathComponent)",
        returnCode: .alertSecondButtonReturn)
      let opened = try XCTUnwrap(fx.group.editor.activeDocument)
      XCTAssertEqual(opened.url, target.resolvingSymlinksInPath(), "承認時のみ Orbe エディター内で開く")
      XCTAssertEqual(
        opened.surface.selectedRange, NSRange(location: opened.text.lineStart(1), length: 0))
      fx.pane.openLink("file://\(sameFile.path)")
    }
  }

  /// PR 画面の diff 本文は `linkSchemes == .web` となり `file://` をリンク化せず `https://` のみリンク化する。
  func testPullRequestDiffBodyExcludesFileURLAndKeepsWebLink() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let repo = try TempGitRepo()
    try repo.write("a.txt", "init\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "init"]).isSuccess)
    let parent = repo.head()
    let webURL = "https://example.com/pr"
    let fileURL = "file://\(repo.root)/a.txt"
    try repo.write("a.txt", "see \(webURL)\nsee \(fileURL)\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "links"]).isSuccess)
    let commit = repo.head()

    let silent = PullRequestSource(
      branchPullRequests: { _, _, _ in }, branchExists: { _, _ in }, content: { _, _ in },
      setViewed: { _, _, _, _ in }, review: { _, _ in }, writeReview: { _, _, _, _, _ in },
      reply: { _, _, _, _, _ in }, results: { _, _ in })
    let prState = PullRequestState.shared(
      for: PullRequestState.Key(
        commonDir: repo.root + "/.git", id: try XCTUnwrap(GitHubItemID(repo: "me/r", number: 7))),
      source: silent)
    let prKey = EditorDiff.Key(
      root: repo.root, path: "a.txt",
      kind: .commit(
        EditorDiff.CommitDiff(
          oid: commit, parent: parent, originalPath: nil, origin: .pullRequest(prState))))
    XCTAssertEqual(EditorDiff.Kind.pullRequest(prState).screen, .pullRequest)

    let fx = makeBareEditorPane(root: repo.root)
    let diff = try fx.group.editor.openDiff(prKey)
    fx.group.editor.selectScreen(.pullRequest)
    fx.group.editor.selectDiffMode(.commits, on: .pullRequest)
    pumpMain(until: { diff.isCaughtUp }, "PR コミット差分が組まれる")
    flush(fx.window)

    let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
    XCTAssertEqual(surface.presentation.linkSchemes, .web)
    let webPoint = try findWindowPoint(for: webURL, in: surface, row: 0, window: fx.window)
    XCTAssertNotEqual(webPoint, .zero)
    let row1Y =
      surface.topInset + CGFloat(surface.rows.y(ofLine: 1) - surface.scrollPosition.y)
      + surface.config.lineHeight / 2
    let startX = surface.surfaceLayout.column + 2
    for step in 0..<80 {
      let candidate = CGPoint(x: startX + CGFloat(step) * 6, y: row1Y)
      XCTAssertNil(surface.link(at: candidate), "PR diff 本文の file:// はリンク化しない")
    }
  }
}
