#if DEBUG
  import AppKit
  import SwiftUI

  enum PrFixtures {
    static let branch = "feature/agent-hooks"
    static let paddingPrefix = "00-pad/"

    enum Answer {
      case pullRequest
      case notFetched
      case emoji
      case noFiles
      case defaultBranch
      case noPullRequest(published: Bool)
      case unavailable(GitHubBranchPullRequestsUnavailable)
      case failed(GitHubFailure)
    }

    @MainActor final class Scene {
      private let tab: WorkspaceTab
      let directory: URL
      let review: PrFixtureReview
      let results: PrFixtureResults
      let faults: Faults
      private let files: Files
      private let realFileCount: Int
      var group: TabGroup { tab.group }
      var pane: EditorPaneView { group.view.editor }
      var panel: PrPanel { pane.pullRequest }
      private var warmWindow: NSWindow?
      private weak var watchedState: PullRequestState?

      var minimumFiles: Int {
        get { files.minimumFiles }
        set { files.minimumFiles = newValue }
      }

      init(
        tab: WorkspaceTab, directory: URL, review: PrFixtureReview, results: PrFixtureResults,
        faults: Faults, files: Files = Files(), realFileCount: Int = 0
      ) {
        self.tab = tab
        self.directory = directory
        self.review = review
        self.results = results
        self.faults = faults
        self.files = files
        self.realFileCount = realFileCount
      }

      func expectedFiles(for minimumFiles: Int) -> Int {
        realFileCount == 0 ? 0 : max(realFileCount, minimumFiles)
      }

      func keepWatching(_ state: PullRequestState) {
        guard watchedState !== state else { return }
        watchedState?.endWatching()
        watchedState = state
        state.beginWatching()
      }

      func cleanup() {
        watchedState?.endWatching()
        watchedState = nil
        warmWindow = nil
        pane.removeFromSuperview()
      }

      func warmUp(size: NSSize = NSSize(width: 1100, height: 640)) {
        let window = NSWindow(
          contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
          backing: .buffered, defer: false)
        window.contentView = pane
        pane.layoutSubtreeIfNeeded()
        warmWindow = window
      }

      var isReady: Bool {
        switch panel.pullRequest.answer {
        case .reading: false
        case .pullRequest(let state):
          state.content != nil && panel.pullRequest.drift != nil && !panel.layout.items.isEmpty
            && (state.review != nil || state.reviewFailure != nil)
            && (state.results != nil || state.resultsFailure != nil)
        case .noPullRequest(let creation): creation.published != .checking
        case .unavailable: true
        }
      }

      var view: some View { PrPane(pane: pane) }

      func push(_ text: String, to path: String = PrFixtureReview.path, subject: String) throws {
        try Data(text.utf8).write(to: directory.appendingPathComponent(path))
        try FixtureGit(directory: directory)(["commit", "-qam", subject])
        panel.state?.reload()
      }

      func openDiff(_ path: String = PrFixtureReview.path) {
        panel.select(.file(path))
        panel.openSelection(.commit)
      }
    }

    @MainActor static func scene(
      _ answer: Answer = .pullRequest, queriesRoot: URL, in place: URL
    ) throws -> Scene {
      let dir = place.appendingPathComponent("orbe-pr-\(UUID().uuidString)", isDirectory: true)
      let base = try makeRepository(dir)
      if case .defaultBranch = answer { try FixtureGit(directory: dir)(["switch", "-q", "main"]) }
      let root = GitWorktreeRoot.root(of: dir.path)
      let review = PrFixtureReview(head: { headCommit(answer, dir: dir) })
      let results = PrFixtureResults(head: { headCommit(answer, dir: dir) })
      let faults = Faults()
      let files = Files()
      let realFileCount = if case .noFiles = answer { 0 } else { 5 }
      let ctx = SourceContext(
        answer: answer, base: base, dir: dir, review: review, results: results, faults: faults,
        files: files)
      _ = BranchPullRequest.shared(for: root, source: source(ctx))
      let group = TabGroup(
        key: root, editorSurfaces: EditorSurfaces(queriesRoot: queriesRoot, language: { .ja }))
      var settings = SettingsLayer()
      settings[SettingKeys.scmAutoFetch] = false
      group.view.editor.settings = { EffectiveSettings(settings) }
      let tab = WorkspaceTab(cwd: dir.path, group: group)
      group.view.add(face: tab.tabFace)
      group.view.show(face: tab.tabFace)
      group.editor.selectScreen(.pullRequest)
      return Scene(
        tab: tab, directory: dir, review: review, results: results, faults: faults, files: files,
        realFileCount: realFileCount)
    }

    private struct SourceContext {
      let answer: Answer
      let base: String
      let dir: URL
      let review: PrFixtureReview
      let results: PrFixtureResults
      let faults: Faults
      let files: Files
    }

    private static let me = GitHubRepoName(nameWithOwner: "orbe/orbe")

    private static func source(_ ctx: SourceContext) -> PullRequestSource {
      let ref = GitHubBranchRef(repo: me, branch: branch)
      let found: GitHubBranchPullRequests.Branch
      switch ctx.answer {
      case .pullRequest, .notFetched, .emoji, .noFiles:
        found = .gitHub(
          ref,
          pullRequests: .success([
            GitHubBranchPR(
              number: 131, headRefName: branch, state: "OPEN", baseRefName: "main",
              headRepository: me, url: "https://github.com/orbe/orbe/pull/131")
          ]))
      case .noPullRequest, .defaultBranch: found = .gitHub(ref, pullRequests: .success([]))
      case .unavailable(let reason): found = .unavailable(reason)
      case .failed(let failure): found = .gitHub(ref, pullRequests: .failure(failure))
      }
      let published: Bool
      if case .noPullRequest(let value) = ctx.answer { published = value } else { published = true }
      let viewed = Viewed()
      return PullRequestSource(
        branchPullRequests: { _, name, completion in
          completion(
            GitHubBranchPullRequests(
              ledger: GitHubRemoteLedger.Resolved(repositories: ["origin": .github(me)]),
              branches: [name: found]))
        },
        branchExists: { _, completion in completion(.success(published)) },
        content: { _, completion in
          if let failure = ctx.faults.content { return completion(.failure(failure)) }
          completion(.success(content(ctx, viewed: viewed.paths)))
        },
        setViewed: { value, paths, _, completion in
          if let failure = ctx.faults.viewed {
            return completion(GitHubViewedWrite(written: [], failure: failure))
          }
          if value { viewed.paths.formUnion(paths) } else { viewed.paths.subtract(paths) }
          completion(GitHubViewedWrite(written: paths, failure: nil))
        },
        review: { _, completion in
          if let failure = ctx.review.readFailure { return completion(.failure(failure)) }
          completion(.success(ctx.review.read()))
        },
        writeReview: { write, _, _, _, completion in ctx.review.write(write, completion: completion)
        },
        reply: { reply, _, _, _, completion in ctx.review.reply(reply, completion: completion) },
        results: { _, completion in completion(ctx.results.read()) })
    }

    private static func headCommit(_ answer: Answer, dir: URL) -> String {
      if case .notFetched = answer { return String(repeating: "0", count: 40) }
      return revision("HEAD", in: dir)
    }

    final class Faults {
      var content: GitHubFailure?
      var viewed: GitHubFailure?
    }

    final class Files {
      var minimumFiles = 0
    }

    private final class Viewed {
      var paths: Set<String> = [
        "src/agent/EmitBuffer.swift", "src/agent/HookRegistry.swift", "docs/spec/hooks.md",
      ]
    }

    private static func content(
      _ ctx: SourceContext, viewed: Set<String>
    ) -> GitHubPullRequestContent {
      let commits = commits(since: ctx.base, in: ctx.dir)
      let lines = lineCounts(since: ctx.base, in: ctx.dir)
      let emoji: Bool = if case .emoji = ctx.answer { true } else { false }
      let real: [(String, GitHubPullRequestContent.Change)] =
        if case .noFiles = ctx.answer {
          []
        } else {
          [
            ("src/agent/StateHooks.swift", .modified), ("src/agent/EmitBuffer.swift", .added),
            ("src/agent/HookRegistry.swift", .modified), ("docs/spec/hooks.md", .added),
            (emoji ? "📝 README.md" : "README.md", .modified),
          ]
        }
      let paddingCount = real.isEmpty ? 0 : max(0, ctx.files.minimumFiles - real.count)
      let padding = (0..<paddingCount).map { String(format: "\(paddingPrefix)f%05d.swift", $0) }
        .map {
          GitHubPullRequestContent.File(
            path: $0, change: .modified, isViewed: viewed.contains($0), additions: 1, deletions: 1)
        }
      let files =
        real.map {
          GitHubPullRequestContent.File(
            path: $0.0, change: $0.1, isViewed: viewed.contains($0.0),
            additions: lines[$0.0]?.added ?? 0, deletions: lines[$0.0]?.deleted ?? 0)
        } + padding
      return GitHubPullRequestContent(
        nodeID: "PR_131", number: 131, title: "StateHooks: emit(coalesce:) で renderer への通知を統一",
        url: "https://github.com/orbe/orbe/pull/131", isDraft: false, state: .open,
        body: description,
        author: "claude", baseRefName: "main", headRefName: branch, baseCommit: ctx.base,
        headCommit: headCommit(ctx.answer, dir: ctx.dir), commitCount: commits.count,
        commits: commits.map {
          .init(
            oid: $0.oid, headline: emoji ? "✨ " + $0.headline + " 🚀" : $0.headline,
            author: $0.author, authoredAt: $0.authoredAt)
        },
        files: files,
        additions: lines.values.reduce(paddingCount) { $0 + $1.added },
        deletions: lines.values.reduce(paddingCount) { $0 + $1.deleted })
    }

    private struct PrPane: NSViewRepresentable {
      let pane: EditorPaneView

      func makeNSView(context: Context) -> EditorPaneView { pane }

      func updateNSView(_ view: EditorPaneView, context: Context) {}
    }
  }

  extension PrFixtures.Scene {
    var isDiffReady: Bool {
      if let diff = pane.diff { return Self.isReady(diff) }
      guard let list = pane.diffList, list.presented != nil, !list.stack.visibleSections.isEmpty
      else { return false }
      if case .commit? = pane.shownDiffList, !pane.isShownCommitListSettled { return false }
      let keys = list.stack.visibleSections.compactMap { $0.base as? EditorDiff.Key }.filter {
        !list.isCollapsed($0)
      }
      return keys.allSatisfy { key in list.diff(of: key).map(Self.isReady) ?? false }
    }

    private static func isReady(_ diff: EditorDiff) -> Bool {
      if case .unavailable = diff.content { return true }
      return diff.content == .ready && diff.placement == .placed && !diff.pending
        && diff.comments?.isSettled ?? true
    }
  }

  extension PrFixtures {
    private static let description = """
      ## 概要

      renderer への通知経路を `applyEmit` から `StateHooks.emit(_:coalesce:)` に統一する。連続する **AgentEvent** は \
      EmitBuffer の tail で畳み込み、メニューバー側の再描画回数を抑える。詳しくは [設計メモ](https://github.com/orbe/orbe/issues/120) を参照。

      ## 変更点

      - `StateHooks.emit` に `coalesce` を足す
      - `EmitBuffer` に tail merge を足す
        1. 同じ種類の知らせは最後の 1 つに畳む
        2. 種類が違えば順序を保ったまま積む
      - ~~applyEmit~~ は消す

      > 描画は最新の状態だけを見せればよい。畳んだ数は、描画の負荷の目安として記録に残す。

      ```swift
      func emit(_ event: AgentEvent, coalesce: Bool = true) {
        if coalesce, let last = buffer.tail, last.merges(event) {
          buffer.replaceTail(with: last.merged(event))
        } else {
          buffer.append(event)
        }
      }
      ```

      | 種類 | 畳む |
      |---|---|
      | progress | する |
      """

    private static let epoch = Date()

    private static func makeRepository(_ dir: URL) throws -> String {
      let write = { (path: String, text: String) in
        let url = dir.appendingPathComponent(path)
        try FileManager.default.createDirectory(
          at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
      }
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let git = FixtureGit(directory: dir)
      try git(["init", "-q", "-b", "main"])
      try git(["config", "user.email", "gallery@orbe.dev"])
      try git(["config", "user.name", "gallery"])
      let commit = { (subject: String, files: [(String, String)]) in
        for (path, text) in files { try write(path, text) }
        try git(["add", "-A"])
        try git(["commit", "-qm", subject])
      }
      let registry = "final class HookRegistry {\n  var hooks: [String] = []\n"
      let readmeTail =
        "知らせは描画の 1 コマの間に何度も届くので、同じ種類の知らせが続けば最後の 1 つに畳み、種類の違う知らせが挟まったら順序を保ったまま積む。畳んだ数は、描画の負荷の目安として記録に残す。"
      try commit(
        "agent: hooks を導入",
        [
          ("README.md", "# agent hooks\n\nエージェントの状態の知らせを描画へ渡す。\(readmeTail)\n"),
          ("src/agent/StateHooks.swift", EditorDiffFixtures.original),
          ("src/agent/HookRegistry.swift", registry + "}\n"),
        ])
      let base = revision("HEAD", in: dir)
      try git(["switch", "-q", "-c", branch])
      try commit(
        "StateHooks: emit(coalesce:) を実装",
        [("src/agent/StateHooks.swift", EditorDiffFixtures.edited)])
      try commit(
        "EmitBuffer: tail merge を追加",
        [
          ("src/agent/EmitBuffer.swift", "final class EmitBuffer {\n  var tail: Int?\n}\n"),
          ("docs/spec/hooks.md", "# hooks\n\n知らせは EmitBuffer の tail で畳んでから描画へ渡す。\n"),
        ])
      try commit(
        "StateHooksTests: testCoalesceSkipsUnrelated",
        [
          ("src/agent/HookRegistry.swift", registry + "  var order: [Int] = []\n}\n"),
          ("README.md", "# agent hooks\n\nエージェントの状態の知らせを、畳んでから描画へ渡す。\(readmeTail)\n"),
        ])
      return base
    }

    private static func commits(
      since base: String, in dir: URL
    ) -> [GitHubPullRequestContent.Commit] {
      let output = GitRunner.shared.runSync(
        ["log", "--reverse", "--format=%H%x09%s", "\(base)..HEAD"], cwd: dir.path)
      let ages: [TimeInterval] = [3 * 86_400, 86_400 + 3_600, 2 * 3_600]
      return (String(bytes: output.stdout, encoding: .utf8) ?? "").split(separator: "\n")
        .enumerated().map { offset, line in
          let fields = line.split(separator: "\t", maxSplits: 1)
          return .init(
            oid: String(fields[0]), headline: String(fields[1]), author: "claude",
            authoredAt: epoch.addingTimeInterval(-(offset < ages.count ? ages[offset] : 0)))
        }
    }

    private static func lineCounts(since base: String, in dir: URL) -> [String: GitLineCounts] {
      let output = GitRunner.shared.runSync(["diff", "--numstat", base, "HEAD"], cwd: dir.path)
      var counts: [String: GitLineCounts] = [:]
      for line in (String(bytes: output.stdout, encoding: .utf8) ?? "").split(separator: "\n") {
        let fields = line.split(separator: "\t", maxSplits: 2)
        guard fields.count == 3 else { continue }
        counts[String(fields[2])] = GitLineCounts(
          added: Int(fields[0]) ?? 0, deleted: Int(fields[1]) ?? 0)
      }
      return counts
    }

    private static func revision(_ name: String, in dir: URL) -> String {
      let output = GitRunner.shared.runSync(["rev-parse", name], cwd: dir.path)
      return (String(bytes: output.stdout, encoding: .utf8) ?? "").trimmingCharacters(in: .newlines)
    }
  }
#endif
