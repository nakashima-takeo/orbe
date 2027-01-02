import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  private static let worktreePaletteSize = NSSize(width: 800, height: 620)

  private func worktreePaletteFlow(
    _ name: String, _ palette: WorktreePaletteModel, appearances: [Bool] = [true],
    steps: [(label: String, action: () -> Void)]
  ) throws {
    try flow(
      name, size: Self.worktreePaletteSize,
      render: {
        ZStack {
          BackgroundGlow()
          WorktreePaletteOverlay(model: palette)
        }
      },
      appearances: appearances, steps: steps)
  }

  private func field(
    _ palette: WorktreePaletteModel, _ key: KeyEquivalent, _ modifiers: EventModifiers = []
  )
    -> () -> Void
  {
    { _ = WorktreePaletteFieldKeys.handle(KeyInput(key, modifiers: modifiers), model: palette) }
  }

  private func card(
    _ palette: WorktreePaletteModel, _ key: KeyEquivalent, _ modifiers: EventModifiers = []
  )
    -> () -> Void
  {
    { _ = WorktreePaletteCardKeys.handle(KeyInput(key, modifiers: modifiers), model: palette) }
  }

  func testWorktreePane() throws {
    let palette = DesignSceneFixtures.worktreePaletteModel()
    palette.classification = DesignSceneFixtures.cleanRows
    try worktreePaletteFlow(
      "worktree_pane", palette,
      steps: [
        ("all", {}),
        ("rail", field(palette, .leftArrow)),
        ("branches", field(palette, .downArrow)),
        ("clean", { for _ in 0..<3 { palette.moveCategory(1) } }),
        ("list", card(palette, .rightArrow)),
        ("next", card(palette, KeyEquivalent("]"), .command)),
        ("previous", field(palette, KeyEquivalent("["), .command)),
      ])
  }

  func testWorktreeRetry() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("orbe-core", isDirectory: true)
    try TempGitRepo.place(at: folder)
    let git = FixtureGit(directory: folder)
    for branch in ["fix/ime-caret", "feat/mcp-automation", "release/0.9"] {
      try git(["branch", branch])
    }
    try git.makeUnreadable()
    let palette = DesignSceneFixtures.worktreePaletteModel(from: .loading)
    let provider = WorktreePaletteDataProvider(
      cwd: folder.path, model: palette, localization: LocalizationStore(language: .ja),
      worktreeTemplate: WorktreePathTemplate.defaultTemplate, openLists: .idle())
    provider.load()
    pumpMain(until: { palette.source != .loading }, "調べ終わらない")
    try worktreePaletteFlow(
      "worktree_retry", palette, appearances: [true, false],
      steps: [
        ("failed", {}),
        ("loading", { palette.submit() }),
        (
          "list",
          {
            try? git.makeReadable()
            provider.load()
            pumpMain(until: { palette.source.repository != nil }, "一覧にならない")
          }
        ),
      ])
  }

  func testWorktreeBranchName() throws {
    let palette = DesignSceneFixtures.worktreePaletteModel()
    func type(_ query: String) {
      palette.query = query
      palette.onQueryChanged()
    }
    try worktreePaletteFlow(
      "worktree_branch_name", palette,
      steps: [
        ("empty", {}),
        ("typing", { type("feat/new-thing") }),
        ("answered", { palette.applyBranchNameCheck("feat/new-thing", isValid: true) }),
        ("existing", { type("fix/ime-caret") }),
      ])
  }

  func testNewBranchBase() throws {
    let palette = DesignSceneFixtures.worktreePaletteNewBranchModel()
    try worktreePaletteFlow(
      "new_branch_base", palette,
      steps: [
        ("previous", {}),
        ("default", field(palette, .backtab)),
        ("current", field(palette, .backtab)),
        ("other", field(palette, .backtab)),
        ("picker", { palette.submit() }),
        ("filter", { palette.basePicker?.query = "session" }),
        ("picked", { palette.submit() }),
      ])
  }

  func testCleanBranch() throws {
    let palette = DesignSceneFixtures.worktreeCleanModel()
    let clean = palette.clean
    let target = clean.selectableRows.firstIndex { $0.group == .caution && $0.branch != nil } ?? 0
    try worktreePaletteFlow(
      "clean_branch", palette,
      steps: [
        ("start", {}),
        ("cursor", { for _ in 0..<target { clean.move(1) } }),
        ("check", card(palette, .space)),
        ("delete", card(palette, .backtab)),
        ("keep", card(palette, .backtab)),
        ("uncheck", card(palette, .space)),
      ])
  }

  func testCleanSelection() throws {
    let palette = DesignSceneFixtures.worktreeCleanModel()
    try worktreePaletteFlow(
      "clean_selection", palette,
      steps: [
        ("start", {}),
        ("uncheck", card(palette, .space)),
        ("away", card(palette, KeyEquivalent("["), .command)),
        ("back", field(palette, KeyEquivalent("]"), .command)),
      ])
  }

  func testWorktreeGithub() throws {
    let palette = DesignSceneFixtures.worktreePaletteAllGitHubModel()
    try worktreePaletteFlow(
      "worktree_github", palette,
      steps: [
        ("all", {}),
        (
          "issues",
          {
            for _ in 0..<2 {
              _ = WorktreePaletteFieldKeys.handle(
                KeyInput("]", modifiers: .command), model: palette)
            }
          }
        ),
        ("assigned", { palette.toggleFilter(.assigned) }),
        ("next", field(palette, .downArrow)),
        ("prompt_off", field(palette, KeyEquivalent("i"), .command)),
        ("base", field(palette, .backtab)),
        ("prs", field(palette, KeyEquivalent("]"), .command)),
      ])
  }

  func testWorktreeFilterKeys() throws {
    let palette = DesignSceneFixtures.worktreePaletteIssuesModel()
    try worktreePaletteFlow(
      "worktree_filter_keys", palette,
      steps: [
        ("start", {}),
        ("focus_first", field(palette, .upArrow)),
        ("toggle_space", field(palette, .space)),
        ("next_chip", field(palette, .rightArrow)),
        (
          "rail",
          {
            for _ in 0..<2 {
              _ = WorktreePaletteFieldKeys.handle(KeyInput(.leftArrow), model: palette)
            }
          }
        ),
        ("list", field(palette, .rightArrow)),
        (
          "empty_up",
          {
            palette.query = "worktree"
            palette.onQueryChanged()
            _ = WorktreePaletteFieldKeys.handle(KeyInput(.upArrow), model: palette)
          }
        ),
        ("toggle_return", field(palette, .return)),
      ])
  }

  func testWorktreeGithubSearch() throws {
    let palette = DesignSceneFixtures.worktreePaletteAllGitHubModel()
    func type(_ query: String) {
      palette.query = query
      palette.onQueryChanged()
    }
    try worktreePaletteFlow(
      "worktree_github_search", palette,
      steps: [
        ("number", { type("#21") }),
        ("title", { type("パレット") }),
        ("issues", { palette.selectCategory(.issues) }),
        ("cross", { type("mcp-automation") }),
      ])
  }

  func testRefresh() throws {
    let palette = DesignSceneFixtures.worktreePaletteModel(from: .staleSample)
    try worktreePaletteFlow(
      "refresh", palette,
      steps: [
        ("enter", { DesignSceneFixtures.enterStaleBranch(palette) }),
        ("down", card(palette, .downArrow)),
        ("up", card(palette, .upArrow)),
        ("exit", card(palette, .escape)),
      ])
  }
}
