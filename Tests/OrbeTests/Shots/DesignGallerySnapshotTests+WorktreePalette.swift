import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {
  func renderWorktreePaletteSnapshots(dir: URL) throws {
    func write(_ n: String, _ m: WorktreePaletteModel, _ w: CGFloat = 800, _ h: CGFloat = 620)
      throws
    { try writeWorktreePalette(n, m, w, h, dir: dir) }
    try write("worktree_palette_design.png", DesignSceneFixtures.worktreePaletteModel())
    try write("worktree_palette_branch.png", DesignSceneFixtures.worktreePaletteBranchModel())
    try write("worktree_palette_rail.png", DesignSceneFixtures.worktreePaletteRailModel())
    try write(
      "worktree_palette_new_branch.png", DesignSceneFixtures.worktreePaletteNewBranchModel())
    try write(
      "worktree_palette_base_picker.png", DesignSceneFixtures.worktreePaletteBasePickerModel())
    try write(
      "worktree_palette_directory.png", DesignSceneFixtures.worktreePaletteDirectoryModel())
    try write(
      "worktree_palette_new_branch_narrow.png",
      DesignSceneFixtures.worktreePaletteNewBranchModel(), 520)
    try write(
      "worktree_palette_preparing.png", DesignSceneFixtures.worktreePalettePreparingModel())
    try write(
      "worktree_palette_skeleton.png", DesignSceneFixtures.worktreePaletteSkeletonModel())
    try write(
      "worktree_palette_filtered.png", DesignSceneFixtures.worktreePaletteFilteredModel())
    try write(
      "worktree_palette_no_match.png", DesignSceneFixtures.worktreePaletteNoMatchModel())
    try write("worktree_palette_many.png", DesignSceneFixtures.worktreePaletteManyModel())
    try write(
      "worktree_palette_many_short.png", DesignSceneFixtures.worktreePaletteManyModel(), 800, 400)
    try write(
      "worktree_palette_narrow.png", DesignSceneFixtures.worktreePaletteManyModel(), 420, 620)
    try renderWorktreeFailureSnapshots(dir: dir)
    try renderWorktreeCleanSnapshots(dir: dir)
    try renderWorktreeGitHubSnapshots(dir: dir)
  }

  private func renderWorktreeFailureSnapshots(dir: URL) throws {
    func write(_ n: String, _ failure: GitFailure, _ w: CGFloat = 800, _ h: CGFloat = 620) throws {
      try writeWorktreePalette(
        n, DesignSceneFixtures.worktreePaletteModel(from: .failed(failure)), w, h, dir: dir)
    }
    let folder = "/Volumes/Shared/projects/storefront/services/checkout-and-payment-gateway"
    let long = GitFailure.reason(
      """
      fatal: detected dubious ownership in repository at '\(folder)'
      To add an exception for this directory, call:
      git config --global --add safe.directory \(folder)
      """)
    try write(
      "worktree_palette_failed.png",
      .reason("fatal: invalid gitfile format: /Volumes/Shared/orbe-core/.git"))
    try write(
      "worktree_palette_failed_location.png",
      .reason(
        """
        fatal: not a git repository (or any of the parent directories): .git
        found /Volumes/Shared/.git, but git did not recognize it as a repository
        """))
    try write("worktree_palette_failed_long.png", long)
    try write("worktree_palette_failed_long_narrow.png", long, 420, 620)
    try write("worktree_palette_failed_timeout.png", .timedOut)
  }

  private func renderWorktreeGitHubSnapshots(dir: URL) throws {
    func write(_ n: String, _ m: WorktreePaletteModel, _ w: CGFloat = 800, _ h: CGFloat = 620)
      throws
    { try writeWorktreePalette(n, m, w, h, dir: dir) }
    try write("worktree_github_all.png", DesignSceneFixtures.worktreePaletteAllGitHubModel())
    try write("worktree_github_issues.png", DesignSceneFixtures.worktreePaletteIssuesModel())
    try write(
      "worktree_github_issues_assigned.png",
      DesignSceneFixtures.worktreePaletteIssuesAssignedModel())
    try write(
      "worktree_github_issues_filter_focus.png",
      DesignSceneFixtures.worktreePaletteIssuesFilterFocusModel())
    try write(
      "worktree_github_issues_filter_focus_on.png",
      DesignSceneFixtures.worktreePaletteIssuesFilterFocusOnModel())
    try write(
      "worktree_github_first_input_off.png",
      DesignSceneFixtures.worktreePaletteFirstInputOffModel())
    try write("worktree_github_prs.png", DesignSceneFixtures.worktreePalettePullRequestsModel())
    try write(
      "worktree_github_prs_checks.png", DesignSceneFixtures.worktreePaletteChecksPendingModel())
    try write(
      "worktree_github_prs_shell.png",
      DesignSceneFixtures.worktreePalettePullRequestsShellModel())
    try write(
      "worktree_github_unopenable.png", DesignSceneFixtures.worktreePaletteUnopenableModel())
    try write(
      "worktree_github_issue_cannot_create.png",
      DesignSceneFixtures.worktreePaletteIssueCannotCreateModel())
    try write(
      "worktree_github_loading.png", DesignSceneFixtures.worktreePaletteGitHubLoadingModel())
    try write("worktree_github_empty.png", DesignSceneFixtures.worktreePaletteGitHubEmptyModel())
    try write(
      "worktree_github_unavailable.png",
      DesignSceneFixtures.worktreePaletteGitHubUnavailableModel())
    try write(
      "worktree_github_cross_category.png",
      DesignSceneFixtures.worktreePaletteCrossCategoryModel())
    try write(
      "worktree_github_prs_narrow.png", DesignSceneFixtures.worktreePalettePullRequestsModel(),
      520)
  }

  private func renderWorktreeCleanSnapshots(dir: URL) throws {
    func write(_ n: String, _ m: WorktreePaletteModel, _ w: CGFloat = 800, _ h: CGFloat = 620)
      throws
    { try writeWorktreePalette(n, m, w, h, dir: dir) }
    try write("worktree_clean.png", DesignSceneFixtures.worktreeCleanModel())
    try write("worktree_clean_rail.png", DesignSceneFixtures.worktreeCleanRailModel())
    try write("worktree_clean_empty.png", DesignSceneFixtures.worktreeCleanEmptyModel())
    try write(
      "worktree_clean_pending.png", DesignSceneFixtures.worktreeCleanPendingModel())
    try write(
      "worktree_clean_branch_delete.png",
      DesignSceneFixtures.worktreeCleanBranchDeleteModel())
    try write(
      "worktree_clean_overflow.png", DesignSceneFixtures.worktreeCleanOverflowModel())
    try write(
      "worktree_clean_deleting.png", DesignSceneFixtures.worktreeCleanDeletingModel())
    try write(
      "worktree_clean_failure.png", DesignSceneFixtures.worktreeCleanFailureModel())
    try write(
      "worktree_clean_failure_multi.png", DesignSceneFixtures.worktreeCleanMultiFailureModel())
    try write("worktree_clean_narrow.png", DesignSceneFixtures.worktreeCleanModel(), 420, 620)
    try write(
      "worktree_clean_rail_narrow.png", DesignSceneFixtures.worktreeCleanRailModel(), 420, 620)
    try write(
      "worktree_clean_empty_narrow.png", DesignSceneFixtures.worktreeCleanEmptyModel(), 420, 620)
    try write(
      "worktree_palette_refresh.png", DesignSceneFixtures.worktreePaletteRefreshModel())
    try write(
      "worktree_palette_refresh_updating.png",
      DesignSceneFixtures.worktreePaletteRefreshUpdatingModel())
    try write(
      "worktree_palette_refresh_failed.png",
      DesignSceneFixtures.worktreePaletteRefreshFailedModel())
  }

  private func writeWorktreePalette(
    _ name: String, _ model: WorktreePaletteModel, _ w: CGFloat, _ h: CGFloat, dir: URL
  ) throws {
    try writePNG(
      ZStack {
        BackgroundGlow()
        WorktreePaletteOverlay(model: model)
      }.frame(width: w, height: h)
        .environment(\.localization, LocalizationStore(language: .systemDefault)),
      size: NSSize(width: w, height: h), name: name, dir: dir)
  }
}
