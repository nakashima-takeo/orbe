import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class WorktreePaletteRefreshRowRenderTests: SnapshotTestCase {

  private let size = NSSize(width: 480, height: 36)

  func testLocalBranchRowDrawsTheSyncPill() throws {
    let plain = try render(item())
    XCTAssertEqual(plain, try render(item()), "前提: 同じ行の描画は決定的（違えば以下の比較が無意味になる）")
    XCTAssertNotEqual(
      try render(item(sync: try sync(ahead: 0, behind: 3))), plain,
      "遅れが画に出ていない——builder が載せても View が読まなければ画面から消える")
  }

  func testSyncPillsStandOnlyForTheSideWithCommits() throws {
    let synced = try width(ahead: 0, behind: 0)
    let aheadOnly = try width(ahead: 3, behind: 0)
    let behindOnly = try width(ahead: 0, behind: 3)
    let both = try width(ahead: 3, behind: 3)

    XCTAssertEqual(synced, 0, accuracy: 0.5, "差が無ければ 1 枚も立たない")
    XCTAssertGreaterThan(behindOnly, 0)
    XCTAssertEqual(aheadOnly, behindOnly, accuracy: 0.5, "↑ と ↓ は同じ形の 1 枚")
    XCTAssertEqual(
      both, aheadOnly + Theme.Space.tick + behindOnly, accuracy: 1.5,
      "両側あるときだけ 2 枚——0 の側が空のピルを占めていない")
  }

  func testFailedRefreshRowDrawsTheReason() throws {
    let host = try failedRow(.fetch(.reason("fatal: could not read from remote repository")))
    XCTAssertEqual(
      host, try failedRow(.fetch(.reason("fatal: could not read from remote repository"))),
      "前提: 同じ行の描画は決定的（違えば以下の比較が無意味になる）")
    XCTAssertNotEqual(
      host, try failedRow(.fetch(.reason("fatal: repository 'origin' not found"))),
      "失敗の理由が画に出ていない")
  }

  private func sync(ahead: Int, behind: Int) throws -> WorktreeBranchSync {
    try XCTUnwrap(
      WorktreeBranchSync(
        GitBranch(
          name: "stale", relativeDate: "1d前",
          upstream: GitUpstream(
            short: "origin/stale", ref: "refs/remotes/origin/stale", remote: "origin",
            remoteRef: "refs/heads/stale", track: .counts(ahead: ahead, behind: behind)))))
  }

  private func item(sync: WorktreeBranchSync? = nil) -> WorktreePaletteItem {
    WorktreePaletteItem(
      kind: .branch(
        WorktreeBranchItem(
          tier: .notCheckedOut, name: "stale", path: nil, relativeDate: "1d前", status: nil,
          sync: sync, pullRequest: nil, tabs: [], agentStateKind: nil, isCurrent: false,
          destination: .localBranch(name: "stale"), key: .local("stale"))))
  }

  private func render(_ item: WorktreePaletteItem) throws -> Data {
    try XCTUnwrap(
      renderPNG(
        WorktreePaletteRow(
          item: item, selected: false, listFocused: true, baseName: nil,
          mainIsOnDefaultBranch: false, onTap: {}, onHoverEnter: {}, onPickBase: {}),
        size: size, dark: true))
  }

  private func width(ahead: Int, behind: Int) throws -> CGFloat {
    NSHostingView(rootView: WorktreePaletteSyncPills(sync: try sync(ahead: ahead, behind: behind)))
      .fittingSize.width
  }

  private func failedRow(_ failure: GitRefreshFailure) throws -> Data {
    let model = WorktreePaletteRefreshModel(
      sync: try sync(ahead: 0, behind: 3), relativeDate: "1d前")
    model.beginUpdating()
    model.fail(failure)
    return try XCTUnwrap(
      renderPNG(
        WorktreePaletteRefreshRow(model: model, choice: .refreshed, onTap: {}, onHoverEnter: {}),
        size: size, dark: true))
  }
}
