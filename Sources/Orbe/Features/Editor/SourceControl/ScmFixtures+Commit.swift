#if DEBUG
  import Foundation

  /// コミット差分・グラフタブ・変更タブ下部の未 push コミットの flow 用 fixture。
  /// 本物の git リポジトリ（bare `origin.git` からの深さ 3 浅いクローン）に、未 push の通常コミット（ローカルブランチ札・
  /// 2 ファイル変更）・未 push のマージコミット（1 つ目の親との差分 2 ファイル・本文あり）・push 済みの通常コミット
  /// （リモートブランチ札・3 ファイル変更）・空コミット・浅いクローン境界の取得不可コミット（`git fetch --unshallow` と
  /// 「再読込」で復帰可能）と、作業ツリーのステージ済み 3 件・変更 3 件を用意する。
  extension ScmFixtures {
    struct CommitScene {
      let scene: Scene
      let latestOid: String
      let mergeOid: String
      let pushedOid: String
      let emptyOid: String
      let shallowOid: String

      @MainActor var pane: EditorPaneView { scene.pane }
      @MainActor var panel: ScmPanel { scene.panel }

      @MainActor var isReady: Bool {
        panel.changes.staged.count == 3 && panel.changes.changes.count == 3
          && panel.graph?.commits.count == 6 && panel.isHeadPushed == false
          && panel.commitTree.commits.count == 6
      }

      @MainActor func cleanup() { scene.cleanup() }
    }

    static let commitBranch = "feat/editor-overlay"

    @MainActor static func commitScene(queriesRoot: URL, in place: URL) throws -> CommitScene {
      let base = place.appendingPathComponent(
        "orbe-scm-commits-\(UUID().uuidString)", isDirectory: true)
      let origin = base.appendingPathComponent("origin.git", isDirectory: true)
      let seed = base.appendingPathComponent("seed", isDirectory: true)
      let dir = base.appendingPathComponent("repo", isDirectory: true)
      let oids = try makeCommitRepository(origin: origin, seed: seed, repo: dir)
      let scene = changesScene(dir, origin: origin, queriesRoot: queriesRoot)
      return CommitScene(
        scene: scene, latestOid: oids.latest, mergeOid: oids.merge, pushedOid: oids.pushed,
        emptyOid: oids.empty, shallowOid: oids.shallow)
    }

    private struct SeedOIDs {
      let pushed: String
      let empty: String
      let shallow: String
    }

    private struct CommitOIDs {
      let latest: String
      let merge: String
      let pushed: String
      let empty: String
      let shallow: String
    }

    private static func makeCommitRepository(origin: URL, seed: URL, repo: URL) throws
      -> CommitOIDs
    {
      let now = Int(Date().timeIntervalSince1970)
      try FileManager.default.createDirectory(at: seed, withIntermediateDirectories: true)
      let rootGit = FixtureGit(directory: origin.deletingLastPathComponent())
      try rootGit(["init", "-q", "--bare", "-b", "main", origin.path])

      let seedOIDs = try buildSeedHistory(seed: seed, origin: origin, now: now)
      try rootGit([
        "clone", "-q", "--no-single-branch", "--depth=3", "--branch", commitBranch,
        "file://" + origin.path, repo.path,
      ])

      let repoOIDs = try buildLocalCommits(repo: repo, now: now)
      try applyCommitWorktreeChanges(in: repo)
      return CommitOIDs(
        latest: repoOIDs.latest, merge: repoOIDs.merge, pushed: seedOIDs.pushed,
        empty: seedOIDs.empty, shallow: seedOIDs.shallow)
    }

    /// `origin` へ push する履歴（浅い境界の外の親 → 浅い境界 → 空コミット → `main` と `feat/editor-overlay` の分岐）を作る。
    private static func buildSeedHistory(seed: URL, origin: URL, now: Int) throws -> SeedOIDs {
      let git = FixtureGit(directory: seed)
      try git(["init", "-q", "-b", "main"])
      try git(["config", "user.email", "mio@orbe.dev"])
      try git(["config", "user.name", "mio"])
      try git(["remote", "add", "origin", origin.path])

      // 浅いクローンの境界より前に残る親コミット（--depth=3 のクローンでは手元に落ちない）。
      try writeCommitFile("README.md", "# orbe\n\n端末とエディターを 1 つの窓で扱う。\n", in: seed)
      try writeCommitFile(
        "Sources/Orbe/App/Layout/AppShell.swift", appShellText(stage: 0), in: seed)
      try writeCommitFile(
        "Sources/Orbe/Features/Editor/ChangesStream.swift", changesStreamText(stage: 0), in: seed)
      try writeCommitFile("docs/spec/editor/faces.md", facesDocText(stage: 0), in: seed)
      try git(["add", "-A"])
      try commit(
        git, message: "init: エディター面の土台", author: "sora <sora@orbe.dev>",
        timestamp: now - 5 * 86_400)

      // 浅い境界になるコミット（親欠落で取得不可。unshallow＋再読込で README.md の差分へ復帰する）。
      try writeCommitFile(
        "README.md", "# orbe\n\n端末とエディターを 1 つの窓で扱う。\n\n## 特徴\n\n- ⌘E でエディター面を重ねる。\n",
        in: seed)
      try git(["add", "-A"])
      try commit(
        git, message: "浅いクローンで取得できない古いコミット（親欠落の検証用）",
        author: "sora <sora@orbe.dev>", timestamp: now - 3 * 86_400)
      let shallowOid = try revParseHead(in: seed)

      // 空コミット。
      try commit(
        git, message: "空コミット（CI 再実行用）", author: "mio <mio@orbe.dev>",
        timestamp: now - 86_400, allowEmpty: true)
      let emptyOid = try revParseHead(in: seed)

      // main 側の変更（マージコミットの 2 つ目の親・1 つ目の親との差分として 2 ファイルが入る）。
      try writeCommitFile(
        "Sources/Orbe/Features/Editor/ChangesStream.swift", changesStreamText(stage: 1), in: seed)
      try writeCommitFile(
        "Sources/Orbe/Features/Editor/EditorOverlay.swift", editorOverlayText(stage: 0), in: seed)
      try git(["add", "-A"])
      try commit(
        git, message: "renderer: ソフトラップ修正と重ね面を追加", author: "sora <sora@orbe.dev>",
        timestamp: now - 3 * 3600)
      try git(["push", "-q", "-u", "origin", "main"])

      // feat/editor-overlay 側の push 済み通常コミット（リモートブランチ札つき・3 ファイル変更）。
      try git(["switch", "-q", "-c", commitBranch, emptyOid])
      try writeCommitFile(
        "Sources/Orbe/App/Layout/AppShell.swift", appShellText(stage: 1), in: seed)
      try writeCommitFile("docs/spec/editor/faces.md", facesDocText(stage: 1), in: seed)
      try writeCommitFile(
        "README.md",
        "# orbe\n\n端末とエディターを 1 つの窓で扱う。\n\n## 特徴\n\n- ⌘E でエディター面を重ねる。\n- 変更・PR・ファイルを 1 つの面で切り替える。\n",
        in: seed)
      try git(["add", "-A"])
      try commit(
        git, message: "端末の上にエディターを重ねる", author: "mio <mio@orbe.dev>",
        timestamp: now - 2 * 3600)
      let pushedOid = try revParseHead(in: seed)
      try git(["push", "-q", "-u", "origin", commitBranch])

      return SeedOIDs(pushed: pushedOid, empty: emptyOid, shallow: shallowOid)
    }

    /// クローンした作業リポジトリに未 push のマージコミットと通常コミットを積む。
    private static func buildLocalCommits(repo: URL, now: Int) throws -> (
      latest: String, merge: String
    ) {
      let git = FixtureGit(directory: repo)
      try git(["config", "user.email", "mio@orbe.dev"])
      try git(["config", "user.name", "mio"])

      // 未 push のマージコミット（1 つ目の親との差分 2 ファイル・本文あり）。
      try git(["merge", "--no-ff", "--no-commit", "origin/main"])
      try commit(
        git,
        message: "Merge branch 'main' into feat/editor-overlay\n\n最新の main のソフトラップ修正を取り込む。",
        author: "mio <mio@orbe.dev>", timestamp: now - 40 * 60)
      let mergeOid = try revParseHead(in: repo)

      // 未 push の通常コミット（ローカルブランチ札つき・2 ファイル変更）。
      try writeCommitFile(
        "Sources/Orbe/App/Layout/AppShell.swift", appShellText(stage: 2), in: repo)
      try writeCommitFile("docs/spec/editor/faces.md", facesDocText(stage: 2), in: repo)
      try git(["add", "-A"])
      try commit(
        git, message: "分割の面と引き手を削除", author: "mio <mio@orbe.dev>",
        timestamp: now - 12 * 60)
      let latestOid = try revParseHead(in: repo)

      return (latestOid, mergeOid)
    }

    /// 変更タブと下部「未 push のコミット」を見本と照合できる状態にする（ステージ済み 3 件・変更 3 件）。
    private static func applyCommitWorktreeChanges(in repo: URL) throws {
      let git = FixtureGit(directory: repo)
      try writeCommitFile(
        "Sources/Orbe/App/Layout/AppShell.swift", appShellText(stage: 3), in: repo)
      try writeCommitFile(
        "Sources/Orbe/Features/Editor/EditorOverlay.swift", editorOverlayText(stage: 1), in: repo)
      try writeCommitFile(
        "Sources/Orbe/Features/Editor/ChangesStream.swift", changesStreamText(stage: 2), in: repo)
      try git(["add", "-A"])

      try writeCommitFile(
        "Sources/Orbe/Features/Editor/ChangesStream.swift", changesStreamText(stage: 3), in: repo)
      try writeCommitFile(
        "Sources/Orbe/Features/Editor/EditorBar.swift",
        "import SwiftUI\n\n/// エディターの上端のバー。面の切り替えと対象を示す。\nstruct EditorBar: View {\n"
          + "  @Bindable var session: EditorSession\n\n"
          + "  var body: some View {\n    HStack(spacing: 6) { EmptyView() }\n  }\n}\n",
        in: repo)
      try writeCommitFile("docs/spec/editor/faces.md", facesDocText(stage: 3), in: repo)
    }

    private static func commit(
      _ git: FixtureGit, message: String, author: String, timestamp: Int, allowEmpty: Bool = false
    ) throws {
      var args = ["commit", "-q"]
      if allowEmpty { args.append("--allow-empty") }
      args += ["-m", message, "--author=\(author)", "--date=@\(timestamp)"]
      try git(args)
    }

    private static func revParseHead(in dir: URL) throws -> String {
      let output = GitRunner.shared.runSync(["rev-parse", "HEAD"], cwd: dir.path)
      guard output.isSuccess else {
        throw FixtureGit.Failure(
          arguments: ["rev-parse", "HEAD"],
          stderr: String(bytes: output.stderr, encoding: .utf8) ?? "")
      }
      return output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func writeCommitFile(_ path: String, _ text: String, in dir: URL) throws {
      let url = dir.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(text.utf8).write(to: url)
    }

    // MARK: - fixture ソース本文

    private static func appShellText(stage: Int) -> String {
      let body: String =
        switch stage {
        case 0:
          "    SplitStage(group: activeGroup)\n      .overlay { FaceHandle(ratio: activeGroup.ratio) }"
        case 1:
          "    GroupFacesContainer(group: activeGroup)\n      .overlay { FaceHandle(ratio: activeGroup.ratio) }"
        case 2:
          "    TerminalStage(tab: activeTab)\n      .overlay { EditorOverlay(session: activeGroup.editor) }"
        default:
          "    TerminalStage(tab: activeTab)\n      .overlay {\n        if activeGroup.isEditorOpen {\n"
            + "          EditorOverlay(session: activeGroup.editor)\n        }\n      }"
        }
      return """
        import SwiftUI

        struct AppShell: View {
          var body: some View {
            ChromeTopBar(model: model.chrome)
            ChromeTabStrip(model: model.tabs)
        \(body)
          }
        }

        """
    }

    private static func editorOverlayText(stage: Int) -> String {
      let content =
        stage == 0
        ? "    VStack(spacing: 0) { EditorBar(session: session) }"
        : "    VStack(spacing: 0) {\n      EditorBar(session: session)\n      EditorContent(session: session)\n    }"
      return """
        import SwiftUI

        /// 端末の上に重なるエディターの面。⌘E で開閉し、⌥ で端末を透かす。
        struct EditorOverlay: View {
          @Bindable var session: EditorSession

          var body: some View {
        \(content)
          }
        }

        """
    }

    private static func changesStreamText(stage: Int) -> String {
      let selection =
        stage == 0
        ? "  @State private var selection: DiffHunk?"
        : "  @State private var selection = LineSelection()"
      let stageBody: String =
        switch stage {
        case 0:
          "  func stage(_ hunk: DiffHunk) async {\n    await git.stageFile(hunk.path)\n"
            + "    await reloadStatus(force: true)\n  }"
        case 1:
          "  func stage(_ hunk: DiffHunk, lines: IndexSet? = nil) async {\n"
            + "    let patch = hunk.patch(selecting: lines)\n    await git.apply(patch, cached: true)\n"
            + "    hunk.markStaged(lines)\n    await reloadStatus()\n  }"
        case 2:
          "  func stage(_ hunk: DiffHunk, lines: IndexSet? = nil) async {\n"
            + "    let patch = hunk.patch(selecting: lines)\n    await git.apply(patch, cached: true)\n"
            + "    hunk.markStaged(lines)\n    await reloadStatus(preserveScroll: true)\n  }"
        default:
          "  func stage(_ hunk: DiffHunk, lines: IndexSet? = nil) async {\n"
            + "    let patch = hunk.patch(selecting: lines)\n    await git.apply(patch, cached: true)\n"
            + "    hunk.markStaged(lines)\n    await reloadStatus(preserveScroll: true)\n"
            + "    selection.clear()\n  }"
        }
      let discardBody =
        stage == 0
        ? "  func discard(_ hunk: DiffHunk) async {\n    await git.checkoutFile(hunk.path)\n  }"
        : "  func discard(_ hunk: DiffHunk, lines: IndexSet? = nil) async {\n"
          + "    await git.apply(hunk.patch(selecting: lines), reverse: true)\n  }"
      let filler1 = (1...14).map { "  // section spacer \($0)" }.joined(separator: "\n")
      let filler2 = (1...12).map { "  // trailing spacer \($0)" }.joined(separator: "\n")
      return """
        import SwiftUI

        struct ChangesStream: View {
          @Bindable var session: EditorSession
        \(selection)
          @Environment(\\.git) private var git

        \(filler1)

        \(stageBody)

        \(filler2)

        \(discardBody)
        }

        """
    }

    private static func facesDocText(stage: Int) -> String {
      switch stage {
      case 0:
        "# 面\n\n端末とエディターを並べて表示する。\n"
      case 1:
        "# 面\n\n端末の上に重なるエディターの面。\n"
      case 2:
        "# 面\n\n端末の上に重なるエディターの面。分割の面と引き手は持たない。\n"
      default:
        "# 面\n\n端末の上に重なるエディターの面。⌘E で開閉し、⌥ で背面の端末を透かす。\n"
      }
    }
  }
#endif
