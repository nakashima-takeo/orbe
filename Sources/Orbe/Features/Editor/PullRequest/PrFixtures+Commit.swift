#if DEBUG
  import AppKit
  import Foundation

  /// PR のコミットタブの flow 用 fixture。
  /// 本物の git リポジトリ（作業リポジトリと bare `origin.git`）の上に、通常コミット（2 ファイル変更）・
  /// マージコミット（本文あり・2 ファイル変更・`isMerge: true`）・空コミット・手元に無いコミット
  /// （`fetchMissing()` と「再読込」で復帰可能）・250 件超過の先頭注記を含む PR #214 を組む。
  extension PrFixtures {
    static let commitBranch = "feat/editor-overlay"
    private static let missingRef = "pr-remote-tip"
    private static let commitRepoName = GitHubRepoName(nameWithOwner: "orbe/orbe")

    @MainActor struct CommitScene {
      let scene: Scene
      let oids: CommitOIDs
      fileprivate let stateBox: CommitContentState

      var normalOid: String { oids.normal }
      var mergeOid: String { oids.merge }
      var emptyOid: String { oids.empty }
      var missingOid: String { oids.missing }
      var pane: EditorPaneView { scene.pane }
      var panel: PrPanel { scene.panel }
      var git: FixtureGit { FixtureGit(directory: scene.directory) }
      var isReady: Bool { scene.isReady && panel.commitTree.commits.count == 4 }
      var isDiffReady: Bool { scene.isDiffReady }

      func warmUp(size: NSSize = NSSize(width: 1440, height: 1000)) {
        scene.warmUp(size: size)
        pane.configure(
          translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
          fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
        pane.layoutSubtreeIfNeeded()
      }

      /// 手元に無いコミットを `origin` から fetch して手元リポジトリへ揃える。
      func fetchMissing() throws {
        try git(["fetch", "-q", "origin", PrFixtures.missingRef])
      }

      /// 250 件超過時の非表示件数を差し替えて PR の中身を読み直す（0 で注記なしへ戻す）。
      func setHiddenOlderCommits(_ count: Int) {
        stateBox.hiddenOlderCommits = max(0, count)
        panel.state?.reload()
      }

      func cleanup() { scene.cleanup() }
    }

    final class CommitContentState {
      var hiddenOlderCommits: Int
      var viewed: Set<String> = [
        "Sources/Orbe/Features/Editor/EditorOverlay.swift", "docs/spec/editor/faces.md",
      ]
      init(hiddenOlderCommits: Int) { self.hiddenOlderCommits = max(0, hiddenOlderCommits) }
    }

    struct CommitOIDs { let base, normal, merge, empty, missing: String }
    private struct BranchOIDs { let normal, merge, empty: String }
    private struct SourceContext {
      let oids: CommitOIDs
      let dir: URL
      let now: Int
      let stateBox: CommitContentState
      let review: PrFixtureReview
      let results: PrFixtureResults
      let faults: Faults
    }

    @MainActor static func commitScene(
      queriesRoot: URL, in place: URL, hiddenOlderCommits: Int = 0
    ) throws -> CommitScene {
      let baseDir = place.appendingPathComponent(
        "orbe-pr-commits-\(UUID().uuidString)", isDirectory: true)
      let repo = baseDir.appendingPathComponent("repo", isDirectory: true)
      let now = Int(Date().timeIntervalSince1970)
      let oids = try makeCommitRepository(
        origin: baseDir.appendingPathComponent("origin.git", isDirectory: true),
        seed: baseDir.appendingPathComponent("seed", isDirectory: true), repo: repo, now: now)
      let root = GitWorktreeRoot.root(of: repo.path)
      let stateBox = CommitContentState(hiddenOlderCommits: hiddenOlderCommits)
      let (review, results, faults) = (
        PrFixtureReview(head: { oids.empty }), PrFixtureResults(head: { oids.empty }), Faults()
      )
      let ctx = SourceContext(
        oids: oids, dir: repo, now: now, stateBox: stateBox,
        review: review, results: results, faults: faults)
      _ = BranchPullRequest.shared(for: root, source: commitSource(ctx))
      let group = TabGroup(
        key: root, editorSurfaces: EditorSurfaces(queriesRoot: queriesRoot, language: { .ja }))
      var settings = SettingsLayer()
      settings[SettingKeys.scmAutoFetch] = false
      group.view.editor.settings = { EffectiveSettings(settings) }
      let tab = WorkspaceTab(cwd: repo.path, group: group)
      group.view.add(face: tab.tabFace)
      group.view.show(face: tab.tabFace)
      group.editor.selectScreen(.pullRequest)
      let scene = Scene(
        tab: tab, directory: repo, review: review, results: results, faults: faults)
      return CommitScene(scene: scene, oids: oids, stateBox: stateBox)
    }

    private static func commitSource(_ ctx: SourceContext) -> PullRequestSource {
      let ref = GitHubBranchRef(repo: commitRepoName, branch: commitBranch)
      let found = GitHubBranchPullRequests.Branch.gitHub(
        ref,
        pullRequests: .success([
          GitHubBranchPR(
            number: 214, headRefName: commitBranch, state: "OPEN", baseRefName: "main",
            headRepository: commitRepoName, url: "https://github.com/orbe/orbe/pull/214")
        ]))
      return PullRequestSource(
        branchPullRequests: { _, name, completion in
          completion(
            GitHubBranchPullRequests(
              ledger: GitHubRemoteLedger.Resolved(
                repositories: ["origin": .github(commitRepoName)]),
              branches: [name: found]))
        },
        branchExists: { _, completion in completion(.success(true)) },
        content: { _, completion in
          if let failure = ctx.faults.content { return completion(.failure(failure)) }
          completion(.success(commitContent(ctx)))
        },
        setViewed: { value, paths, _, completion in
          if let failure = ctx.faults.viewed {
            return completion(GitHubViewedWrite(written: [], failure: failure))
          }
          if value {
            ctx.stateBox.viewed.formUnion(paths)
          } else {
            ctx.stateBox.viewed.subtract(paths)
          }
          completion(GitHubViewedWrite(written: paths, failure: nil))
        },
        review: { _, completion in
          if let failure = ctx.review.readFailure { return completion(.failure(failure)) }
          completion(.success(commitReview(head: ctx.oids.empty, now: ctx.now)))
        },
        writeReview: { write, _, _, _, completion in ctx.review.write(write, completion: completion)
        },
        reply: { reply, _, _, _, completion in ctx.review.reply(reply, completion: completion) },
        results: { _, completion in completion(ctx.results.read()) })
    }

    private static func commitContent(_ ctx: SourceContext) -> GitHubPullRequestContent {
      let counts = diffLineCounts(from: ctx.oids.base, to: ctx.oids.empty, in: ctx.dir)
      let fileSpecs: [(String, GitHubPullRequestContent.Change)] = [
        ("Sources/Orbe/App/Layout/AppShell.swift", .modified),
        ("Sources/Orbe/Features/Editor/EditorOverlay.swift", .added),
        ("Sources/Orbe/Features/Editor/ChangesStream.swift", .modified),
        ("docs/spec/editor/faces.md", .modified),
      ]
      let date = { (ago: Int) in Date(timeIntervalSince1970: TimeInterval(ctx.now - ago)) }
      let commits: [GitHubPullRequestContent.Commit] = [
        .init(
          oid: ctx.oids.normal, headline: "分割の面と引き手を削除", author: "mio",
          authoredAt: date(3 * 86_400), isMerge: false),
        .init(
          oid: ctx.oids.merge, headline: "Merge branch 'main' into feat/editor-overlay",
          author: "mio", authoredAt: date(86_400 + 3_600), isMerge: true),
        .init(
          oid: ctx.oids.empty, headline: "空コミット（CI 再実行用）", author: "mio",
          authoredAt: date(2 * 3_600), isMerge: false),
        .init(
          oid: ctx.oids.missing, headline: "README: オーバーレイの操作説明を追加", author: "sora",
          authoredAt: date(30 * 60), isMerge: false),
      ]
      return GitHubPullRequestContent(
        nodeID: "PR_214", number: 214, title: "エディターを ⌘E のオーバーレイに変更",
        url: "https://github.com/orbe/orbe/pull/214", isDraft: false, state: .open,
        body: "## 概要\n\n端末とエディターの分割面を廃止し、⌘E で端末の上に重なるオーバーレイ構成へ統一する。",
        author: "mio", baseRefName: "main", headRefName: commitBranch,
        baseCommit: ctx.oids.base, headCommit: ctx.oids.empty,
        commitCount: commits.count + ctx.stateBox.hiddenOlderCommits, commits: commits,
        files: fileSpecs.map {
          .init(
            path: $0.0, change: $0.1, isViewed: ctx.stateBox.viewed.contains($0.0),
            additions: counts[$0.0]?.added ?? 0, deletions: counts[$0.0]?.deleted ?? 0)
        },
        additions: counts.values.reduce(0) { $0 + $1.added },
        deletions: counts.values.reduce(0) { $0 + $1.deleted })
    }

    private struct ThreadSpec {
      let id, path, author, body: String
      let line, secondsAgo: Int
      let resolved: Bool
    }

    private static func commitReview(head: String, now: Int) -> GitHubPullRequestReview {
      let specs: [ThreadSpec] = [
        .init(
          id: "T_pr_appshell", path: "Sources/Orbe/App/Layout/AppShell.swift", author: "sora",
          body: "オーバーレイを閉じたとき、端末へ first responder が戻ることをテストで固定したいです。",
          line: 7, secondsAgo: 12 * 60, resolved: false),
        .init(
          id: "T_pr_stream", path: "Sources/Orbe/Features/Editor/ChangesStream.swift",
          author: "ren",
          body: "行選択で未変更の行が含まれた場合、パッチ生成側で安全に除外されますか？",
          line: 23, secondsAgo: 28 * 60, resolved: false),
        .init(
          id: "T_pr_faces", path: "docs/spec/editor/faces.md", author: "mio",
          body: "仕様の文を現状の構成に合わせました。", line: 3, secondsAgo: 25 * 3_600, resolved: true),
        .init(
          id: "T_pr_overlay", path: "Sources/Orbe/Features/Editor/EditorOverlay.swift",
          author: "ren",
          body: "透かしの責務がすっきりして読みやすいです。", line: 4, secondsAgo: 24 * 3_600, resolved: true),
      ]
      let threads = specs.map { s in
        GitHubPullRequestReview.Thread(
          id: s.id, path: s.path,
          lines: GitHubLineRange(start: nil, end: GitHubLine(side: .new, line: s.line)),
          isResolved: s.resolved, canReply: true, canResolve: !s.resolved, canUnresolve: s.resolved,
          comments: [
            .init(
              id: "C_\(s.id)", url: "https://github.com/orbe/orbe/pull/214#discussion_\(s.id)",
              author: s.author, body: s.body,
              createdAt: Date(timeIntervalSince1970: TimeInterval(now - s.secondsAgo)),
              isPending: false)
          ])
      }
      return GitHubPullRequestReview(
        viewerIsAuthor: false, headCommit: head, pendingReview: nil, threads: threads)
    }

    // MARK: - git リポジトリ構築

    private static func makeCommitRepository(
      origin: URL, seed: URL, repo: URL, now: Int
    ) throws -> CommitOIDs {
      try FileManager.default.createDirectory(at: seed, withIntermediateDirectories: true)
      let rootGit = FixtureGit(directory: origin.deletingLastPathComponent())
      try rootGit(["init", "-q", "--bare", "-b", "main", origin.path])
      let seedGit = FixtureGit(directory: seed)
      try seedGit(["init", "-q", "-b", "main"])
      try seedGit(["config", "user.email", "mio@orbe.dev"])
      try seedGit(["config", "user.name", "mio"])
      try seedGit(["remote", "add", "origin", origin.path])

      let base = try buildBaseAndMainCommits(seedGit, now: now)
      try seedGit(["push", "-q", "-u", "origin", "main"])
      let branchOids = try buildFeatureCommits(seedGit, base: base, now: now)
      try seedGit(["push", "-q", "-u", "origin", commitBranch])
      try rootGit(["clone", "-q", "--branch", commitBranch, "file://" + origin.path, repo.path])

      try seedGit(["switch", "-q", "-c", missingRef])
      let readme =
        "# orbe\n\n端末とエディターを 1 つの窓で扱う。\n\n## 操作\n\n- ⌘E でエディター面を開閉する。\n- ⌥ で背面の端末を透かす。\n"
      let missingOid = try commitFiles(
        seedGit,
        .init(
          files: [("README.md", readme)], message: "README: オーバーレイの操作説明を追加",
          author: "sora <sora@orbe.dev>", timestamp: now - 30 * 60))
      try seedGit(["push", "-q", "origin", missingRef])
      return CommitOIDs(
        base: base, normal: branchOids.normal, merge: branchOids.merge,
        empty: branchOids.empty, missing: missingOid)
    }

    private struct CommitSpec {
      var files: [(String, String)] = []
      let message: String
      var author = "mio <mio@orbe.dev>"
      let timestamp: Int
      var allowEmpty = false
    }

    private static func buildBaseAndMainCommits(_ git: FixtureGit, now: Int) throws -> String {
      let base = try commitFiles(
        git,
        .init(
          files: [
            ("README.md", "# orbe\n\n端末とエディターを 1 つの窓で扱う。\n"),
            ("Sources/Orbe/App/Layout/AppShell.swift", appShellSource(stage: 0)),
            ("Sources/Orbe/Features/Editor/ChangesStream.swift", changesStreamSource(stage: 0)),
            ("docs/spec/editor/faces.md", "# 面\n\n端末とエディターを並べて表示する。\n"),
          ], message: "init: エディター面の土台", author: "sora <sora@orbe.dev>",
          timestamp: now - 5 * 86_400))
      _ = try commitFiles(
        git,
        .init(
          files: [
            ("Sources/Orbe/Features/Editor/ChangesStream.swift", changesStreamSource(stage: 1)),
            ("Sources/Orbe/Features/Editor/EditorOverlay.swift", editorOverlaySource),
          ], message: "renderer: ソフトラップ修正と重ね面を追加", author: "sora <sora@orbe.dev>",
          timestamp: now - 2 * 86_400))
      return base
    }

    private static func buildFeatureCommits(
      _ git: FixtureGit, base: String, now: Int
    ) throws -> BranchOIDs {
      try git(["switch", "-q", "-c", commitBranch, base])
      let normalOid = try commitFiles(
        git,
        .init(
          files: [
            ("Sources/Orbe/App/Layout/AppShell.swift", appShellSource(stage: 1)),
            ("docs/spec/editor/faces.md", "# 面\n\n端末の上に重なるエディターの面。分割の面と引き手は持たない。\n"),
          ], message: "分割の面と引き手を削除", timestamp: now - 3 * 86_400))
      try git(["merge", "--no-ff", "--no-commit", "main"])
      let mergeOid = try commitFiles(
        git,
        .init(
          message: "Merge branch 'main' into feat/editor-overlay\n\n最新の main のソフトラップ修正を取り込む。",
          timestamp: now - 86_400 - 3_600))
      let emptyOid = try commitFiles(
        git, .init(message: "空コミット（CI 再実行用）", timestamp: now - 2 * 3_600, allowEmpty: true))
      return BranchOIDs(normal: normalOid, merge: mergeOid, empty: emptyOid)
    }

    private static func commitFiles(_ git: FixtureGit, _ spec: CommitSpec) throws -> String {
      for (path, text) in spec.files {
        let url = git.directory.appendingPathComponent(path)
        try FileManager.default.createDirectory(
          at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
      }
      if !spec.files.isEmpty { try git(["add", "-A"]) }
      var args = ["commit", "-q"]
      if spec.allowEmpty { args.append("--allow-empty") }
      args += ["-m", spec.message, "--author=\(spec.author)", "--date=@\(spec.timestamp)"]
      try git(args)
      let output = GitRunner.shared.runSync(["rev-parse", "HEAD"], cwd: git.directory.path)
      guard output.isSuccess else {
        throw FixtureGit.Failure(arguments: ["rev-parse", "HEAD"], stderr: "")
      }
      return output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func diffLineCounts(
      from base: String, to head: String, in dir: URL
    ) -> [String: GitLineCounts] {
      GitRunner.shared.runSync(["diff", "--numstat", base, head], cwd: dir.path).stdoutText
        .split(separator: "\n").reduce(into: [:]) { counts, line in
          let f = line.split(separator: "\t", maxSplits: 2)
          guard f.count == 3 else { return }
          counts[String(f[2])] = GitLineCounts(added: Int(f[0]) ?? 0, deleted: Int(f[1]) ?? 0)
        }
    }

    private static let editorOverlaySource =
      "import SwiftUI\n\n/// 端末の上に重なるエディターの面。⌘E で開閉し、⌥ で端末を透かす。\n"
      + "struct EditorOverlay: View {\n  @Bindable var session: EditorSession\n\n"
      + "  var body: some View {\n    VStack(spacing: 0) {\n      EditorBar(session: session)\n"
      + "      EditorContent(session: session)\n    }\n  }\n}\n"

    private static func appShellSource(stage: Int) -> String {
      let body =
        stage == 0
        ? "    GroupFacesContainer(group: activeGroup)\n      .overlay { FaceHandle(ratio: activeGroup.ratio) }"
        : "    TerminalStage(tab: activeTab)\n      .overlay { EditorOverlay(session: activeGroup.editor) }"
      return "import SwiftUI\n\nstruct AppShell: View {\n  var body: some View {\n"
        + "    ChromeTopBar(model: model.chrome)\n    ChromeTabStrip(model: model.tabs)\n"
        + "\(body)\n  }\n}\n"
    }

    private static func changesStreamSource(stage: Int) -> String {
      let s0 = stage == 0
      let sel =
        s0
        ? "  @State private var selection: DiffHunk?"
        : "  @State private var selection = LineSelection()"
      let st =
        s0
        ? [
          "  func stage(_ hunk: DiffHunk) async {", "    await git.stageFile(hunk.path)",
          "    await reloadStatus(force: true)", "  }",
        ]
        : [
          "  func stage(_ hunk: DiffHunk, lines: IndexSet? = nil) async {",
          "    let patch = hunk.patch(selecting: lines)",
          "    await git.apply(patch, cached: true)", "    hunk.markStaged(lines)",
          "    await reloadStatus()", "  }",
        ]
      let dc =
        s0
        ? [
          "  func discard(_ hunk: DiffHunk) async {", "    await git.checkoutFile(hunk.path)",
          "  }",
        ]
        : [
          "  func discard(_ hunk: DiffHunk, lines: IndexSet? = nil) async {",
          "    await git.apply(hunk.patch(selecting: lines), reverse: true)", "  }",
        ]
      let head = [
        "import SwiftUI", "", "struct ChangesStream: View {",
        "  @Bindable var session: EditorSession", sel, "  @Environment(\\.git) private var git", "",
      ]
      let sp1 = (1...14).map { "  // section spacer \($0)" }
      let sp2 = (1...12).map { "  // trailing spacer \($0)" }
      return (head + sp1 + [""] + st + [""] + sp2 + [""] + dc + ["}", ""]).joined(separator: "\n")
    }
  }
#endif
