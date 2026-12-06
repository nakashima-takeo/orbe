#if DEBUG
  import Foundation

  /// 「すべての変更」と重なり箇所の 2 ステップ連結の flow 用 fixture。
  /// 1 つの一時リポジトリに、見本 `design-v4` の `Settings.swift`（ステージ済みのみ・①再編集・②元に戻す・③足して消す・
  /// 未ステージのみ）に加え、④消して戻す・複数行部分重なり（折り返し含む）・隣接分離・離れた両方・`AM`・`AD`・`DU`・
  /// ステージ済みのみ・未ステージのみ・重編集 `RM`・`git add -N`・未追跡・削除を用意する。
  extension ScmFixtures {
    @MainActor static func allChangesScene(queriesRoot: URL, in place: URL) throws -> Scene {
      let dir = place.appendingPathComponent(
        "orbe-scm-all-changes-\(UUID().uuidString)", isDirectory: true)
      try makeAllChangesRepository(dir)
      return changesScene(dir, origin: nil, queriesRoot: queriesRoot)
    }

    private static func makeAllChangesRepository(_ dir: URL) throws {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let git = FixtureGit(directory: dir)
      try git(["init", "-q", "-b", "main"])
      try git(["config", "user.email", "gallery@orbe.dev"])
      try git(["config", "user.name", "gallery"])

      try writeHeadFiles(in: dir)
      try git(["add", "-A"])
      try git(["commit", "-qm", "base: all-changes fixture"])

      try applyStagedChanges(in: dir, git: git)
      try applyWorktreeChanges(in: dir, git: git)
    }

    private static func writeFile(_ path: String, _ text: String, in dir: URL) throws {
      let url = dir.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(text.utf8).write(to: url)
    }

    private static func writeHeadFiles(in dir: URL) throws {
      try writeFile("Sources/Demo/Settings.swift", settingsText(stage: .head), in: dir)
      try writeFile(
        "Sources/Overlap/01_RestoreAndPartial.swift", restorePartialText(stage: .head), in: dir)
      try writeFile(
        "Sources/Overlap/04_DeletedUntracked.swift",
        "struct RemovedThenRecreated {\n  let version = 1\n}\n", in: dir)
      try writeFile(
        "Sources/States/01_StagedOnly.swift",
        "struct StagedOnly {\n  let flag = false\n}\n", in: dir)
      try writeFile(
        "Sources/States/02_UnstagedOnly.swift",
        "struct UnstagedOnly {\n  let count = 1\n}\n", in: dir)
      try writeFile(
        "Sources/States/03_OldName.swift",
        "struct OldName {\n  let alpha = 1\n  let beta = 2\n  let gamma = 3\n}\n", in: dir)
      try writeFile(
        "Sources/States/06_Deleted.swift",
        "struct Obsolete {\n  let unused = true\n}\n", in: dir)
    }

    private static func applyStagedChanges(in dir: URL, git: FixtureGit) throws {
      try writeFile("Sources/Demo/Settings.swift", settingsText(stage: .staged), in: dir)
      try writeFile(
        "Sources/Overlap/01_RestoreAndPartial.swift", restorePartialText(stage: .staged), in: dir)
      try writeFile(
        "Sources/Overlap/02_AddedModified.swift", addedModifiedText(edited: false), in: dir)
      try writeFile(
        "Sources/Overlap/03_AddedDeleted.swift",
        "struct TempAdded {\n  let value = 42\n}\n", in: dir)
      try git(["rm", "-q", "Sources/Overlap/04_DeletedUntracked.swift"])
      try writeFile(
        "Sources/States/01_StagedOnly.swift",
        "struct StagedOnly {\n  let flag = true\n}\n", in: dir)
      try git(["mv", "Sources/States/03_OldName.swift", "Sources/States/03_RenamedEdited.swift"])
      try writeFile(
        "Sources/States/03_RenamedEdited.swift",
        "struct RenamedEdited {\n  let alpha = 1\n  let beta = 2\n  let gamma = 3\n}\n", in: dir)
      try git(["add", "-A"])
    }

    private static func applyWorktreeChanges(in dir: URL, git: FixtureGit) throws {
      try writeFile("Sources/Demo/Settings.swift", settingsText(stage: .worktree), in: dir)
      try writeFile(
        "Sources/Overlap/01_RestoreAndPartial.swift", restorePartialText(stage: .worktree), in: dir)
      try writeFile(
        "Sources/Overlap/02_AddedModified.swift", addedModifiedText(edited: true), in: dir)
      try FileManager.default.removeItem(
        at: dir.appendingPathComponent("Sources/Overlap/03_AddedDeleted.swift"))
      try writeFile(
        "Sources/Overlap/04_DeletedUntracked.swift",
        "struct RemovedThenRecreated {\n  let version = 2\n  let fresh = true\n}\n", in: dir)
      try writeFile(
        "Sources/States/02_UnstagedOnly.swift",
        "struct UnstagedOnly {\n  let count = 2\n}\n", in: dir)
      try writeFile(
        "Sources/States/03_RenamedEdited.swift",
        "struct RenamedEdited {\n  let alpha = 10\n  let beta = 20\n  let gamma = 30\n  let delta = 40\n}\n",
        in: dir)
      try writeFile(
        "Sources/States/04_IntentToAdd.swift",
        "struct IntentToAdd {\n  let pending = true\n}\n", in: dir)
      try git(["add", "-N", "Sources/States/04_IntentToAdd.swift"])
      try writeFile(
        "Sources/States/05_Untracked.swift",
        "struct UntrackedFile {\n  let note = \"new\"\n}\n", in: dir)
      try FileManager.default.removeItem(
        at: dir.appendingPathComponent("Sources/States/06_Deleted.swift"))
    }

    private enum Stage { case head, staged, worktree }

    /// 見本 `design-v4` の `Settings.swift` と同じ行番号・5 ハンク構成。
    private static func settingsText(stage: Stage) -> String {
      let retries = stage == .head ? 3 : 5
      let aVal = stage == .head ? 1 : (stage == .staged ? 2 : 3)
      let bVal = stage == .staged ? 20 : 10
      let timeout = stage == .worktree ? 60 : 30
      var lines: [String] = [
        "import Foundation",
        "",
        "struct Limits {",
        "  let retries = \(retries)",
        "  let backoff = 0.5",
        "}",
        "// pad 7",
        "// pad 8",
        "// pad 9",
        "",
        "func sample() -> Int {",
        "  let a = \(aVal)",
        "  return a * 2",
        "}",
        "// pad 15",
        "// pad 16",
        "// pad 17",
        "// pad 18",
        "// pad 19",
        "// pad 20",
        "// pad 21",
        "",
        "func retryLimit() -> Int {",
        "  let b = \(bVal)",
        "  return b",
        "}",
        "// pad 27",
        "// pad 28",
        "// pad 29",
        "// pad 30",
        "// pad 31",
        "// pad 32",
        "// pad 33",
        "",
        "func run() {",
      ]
      if stage == .staged { lines.append("  print(\"debug\")") }
      lines.append(contentsOf: [
        "  start()",
        "}",
        "// pad 38",
        "// pad 39",
        "// pad 40",
        "// pad 41",
        "// pad 42",
        "// pad 43",
        "// pad 44",
        "// pad 45",
        "",
        "struct Network {",
        "  let timeout = \(timeout)",
        "  let keepAlive = true",
        "}",
      ])
      return lines.joined(separator: "\n") + "\n"
    }

    /// ④消して戻す・複数行部分重なり（折り返し行含む）・隣接分離・離れた両方。
    private static func restorePartialText(stage: Stage) -> String {
      var lines: [String] = ["struct OverlapCases {"]
      if stage != .staged { lines.append("  let keep = \"a\"") }
      lines.append(contentsOf: [
        "  let spacer1 = 1",
        "  let spacer2 = 2",
      ])
      switch stage {
      case .head:
        lines.append(contentsOf: [
          "  let line1 = \"old-1\"",
          "  let line2 = \"old-2\"",
          "  let line3 = \"old-3\"",
          "  let line4 = \"old-4\"",
        ])
      case .staged:
        lines.append(contentsOf: [
          "  let line1 = \"staged-1\"",
          "  let line2 = \"staged-2 with a sufficiently long description "
            + "to wrap cleanly across lines in side-by-side mode\"",
          "  let line3 = \"staged-3\"",
          "  let line4 = \"staged-4\"",
        ])
      case .worktree:
        lines.append(contentsOf: [
          "  let line1 = \"staged-1\"",
          "  let line2 = \"worktree-2 with an even longer description "
            + "so that wrapping alignment and leading bar are exercised\"",
          "  let line3 = \"staged-3\"",
          "  let line4 = \"worktree-4\"",
        ])
      }
      lines.append(contentsOf: [
        "  let spacer3 = 3",
        "  let spacer4 = 4",
        stage == .head ? "  let adjStaged = 1" : "  let adjStaged = 2",
        stage == .worktree ? "  let adjUnstaged = 2" : "  let adjUnstaged = 1",
        "  let spacer5 = 5",
        "  let spacer6 = 6",
        "  let spacer7 = 7",
        "  let spacer8 = 8",
        "  let spacer9 = 9",
        "  let spacer10 = 10",
        stage == .worktree ? "  let farUnstaged = true" : "  let farUnstaged = false",
        "}",
      ])
      return lines.joined(separator: "\n") + "\n"
    }

    private static func addedModifiedText(edited: Bool) -> String {
      (1...10).map { index in
        if index == 5, edited { return "  let item5 = 500 // edited" }
        return "  let item\(index) = \(index)"
      }.joined(separator: "\n") + "\n"
    }
  }

  extension ScmFixtures.Scene {
    /// `allChangesScene` の 11 ファイルが揃った。
    var isAllChangesReady: Bool { panel.changes.all.count == 11 }
  }
#endif
