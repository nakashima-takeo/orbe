import SwiftUI
import XCTest

@testable import Orbe

/// worktree パレットの gallery（一覧の各状態と掃除の 3 画面。ファイル分割の拡張）。
extension DesignGallerySnapshotTests {
  /// worktree パレット（実データ形の決定的サンプル・overlay ごと・突合用）。
  /// 見本（すべて・空入力 / ブランチ名入力 / Branches / 掃除）と同じカード幅 768 で並べる。多件数は低い窓（400）で
  /// 一覧の内部スクロール、狭幅（420）で名前の縮みを検証する。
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
    // 狭い窓でもベースの選択肢と行の札がカードからはみ出さない（名前が縮む）。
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
    try renderWorktreeCleanSnapshots(dir: dir)
    try renderWorktreeGitHubSnapshots(dir: dir)
  }

  /// Issue・PR の画面（見本の Issues / PRs / すべて）と、一覧の状態（読み込み中・0 件・使えない・すべてへの案内）。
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
    // 狭い窓でも札の並び・行の札・プレビューの操作欄がカードからはみ出さない。
    try write(
      "worktree_github_prs_narrow.png", DesignSceneFixtures.worktreePalettePullRequestsModel(),
      520)
  }

  /// 掃除と最新化の画面。
  private func renderWorktreeCleanSnapshots(dir: URL) throws {
    func write(_ n: String, _ m: WorktreePaletteModel, _ w: CGFloat = 800, _ h: CGFloat = 620)
      throws
    { try writeWorktreePalette(n, m, w, h, dir: dir) }
    // 掃除の 3 画面: 選択（既定 / 0 件 / ブランチも削除）/ 削除中 / 一部失敗。
    try write("worktree_clean.png", DesignSceneFixtures.worktreeCleanModel())
    try write("worktree_clean_rail.png", DesignSceneFixtures.worktreeCleanRailModel())
    try write("worktree_clean_empty.png", DesignSceneFixtures.worktreeCleanEmptyModel())
    // 行ごとの準備完了の途中経過（未確定行は回転グリフ・確定した安全行だけチェックが灯る）。
    try write(
      "worktree_clean_pending.png", DesignSceneFixtures.worktreeCleanPendingModel())
    try write(
      "worktree_clean_branch_delete.png",
      DesignSceneFixtures.worktreeCleanBranchDeleteModel())
    // ピルが 3 枚競合して溢れた語が下部プレビューへ回る行（`locked` が消えていないことの証拠）。
    try write(
      "worktree_clean_overflow.png", DesignSceneFixtures.worktreeCleanOverflowModel())
    try write(
      "worktree_clean_deleting.png", DesignSceneFixtures.worktreeCleanDeletingModel())
    try write(
      "worktree_clean_failure.png", DesignSceneFixtures.worktreeCleanFailureModel())
    try write(
      "worktree_clean_failure_multi.png", DesignSceneFixtures.worktreeCleanMultiFailureModel())
    // 右クラスタが 2 枚のピルで最も詰まる画面なので、狭窓の証拠を残す。
    try write("worktree_clean_narrow.png", DesignSceneFixtures.worktreeCleanModel(), 420, 620)
    // キー表記が無い状態（左レール操作中・0 件）の極狭幅でも空枠のボタンを残さない。
    try write(
      "worktree_clean_rail_narrow.png", DesignSceneFixtures.worktreeCleanRailModel(), 420, 620)
    try write(
      "worktree_clean_empty_narrow.png", DesignSceneFixtures.worktreeCleanEmptyModel(), 420, 620)
    // 最新化の 3 画面: 選択（既定）/ 最新化中（busy フッタ）/ 失敗（行 0 が失敗・カーソルは行 1）。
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
