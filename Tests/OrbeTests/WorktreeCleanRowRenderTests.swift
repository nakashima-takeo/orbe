import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class WorktreeCleanRowRenderTests: SnapshotTestCase {

  private let size = NSSize(width: 640, height: 96)

  func testPreviewDrawsTheLossNotes() throws {
    try assertDraws(
      pick: { !$0.lossNotes.isEmpty },
      strip: { $0.with(lossNotes: []) },
      render: previewPNG,
      message: "損失の内訳が描かれていない")
  }

  func testSubmoduleCommitsAreNamedByWhereTheyAreMissing() {
    let text = { WorktreeCleanChip.text(.submoduleCommits($0), LocalizationStore(language: $1)) }
    XCTAssertEqual(text(2, .ja), "サブモジュールの、リモートに無いコミット 2 件")
    XCTAssertEqual(text(1, .en), "1 submodule commit not on a remote")
    XCTAssertEqual(text(2, .en), "2 submodule commits not on a remote")
  }

  func testPreviewDrawsTheOverflowNotes() throws {
    try assertDraws(
      pick: { !$0.overflowNotes.isEmpty },
      strip: { $0.with(overflowNotes: []) },
      render: previewPNG,
      message: "溢れた語が描かれていない")
  }

  func testNarrowPreviewHelpIncludesMergedPRAndFullContainmentTarget() throws {
    let target = "release/2026-12-long-term-support"
    let facts = WorktreeCleanFacts(
      path: "/wt/x", branch: "big/x", upstream: "origin/big/x", track: .gone,
      closedPR: WorktreeCleanPR(number: 123, isMerged: true, base: "develop"),
      openPR: .none, status: GitWorktreeStatusCounts(modified: 0, untracked: 0),
      containment: .patchEquivalent(target: "origin/\(target)"), operation: .none,
      submoduleCommits: 0, unreferencedCommits: 0)
    let model = WorktreeCleanModel()
    model.apply(rows: WorktreeCleanClassifier.classify([facts]))
    XCTAssertEqual(model.cursorRow?.overflowNotes, [.mergedInto(target)])

    enableSwiftUIAccessibility()
    let width = 388 - WorktreePaletteRail.width - Theme.Stroke.hairline
    let previewSize = NSSize(width: width, height: size.height)
    let window = NSWindow(
      contentRect: NSRect(origin: Self.offscreenOrigin, size: previewSize),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let host = NSHostingView(rootView: WorktreeCleanPreview(model: model))
    host.sizingOptions = []
    window.contentView = host
    defer { window.contentView = nil }
    placeOffscreen(window)
    let help = try accessibilityNodes(in: window).compactMap(\.help)
    let expected = "PR #123 merged → develop · [gone] · merged → \(target)"
    XCTAssertTrue(help.contains(expected), "プレビューのヘルプに「\(expected)」がありません。\(help)")
  }

  func testRowDrawsTheChips() throws {
    try assertDraws(
      pick: { !$0.chips.isEmpty },
      strip: { $0.with(chips: []) },
      render: rowPNG,
      message: "右クラスタが描かれていない")
  }

  func testMergedPRChipDrawsTheBaseBranch() throws {
    let chipSize = NSSize(width: 220, height: 24)
    let develop = try XCTUnwrap(
      renderPNG(
        WorktreeCleanChip(chip: .mergedPR(123, base: "develop")), size: chipSize, dark: true)
    )
    let main = try XCTUnwrap(
      renderPNG(WorktreeCleanChip(chip: .mergedPR(123, base: "main")), size: chipSize, dark: true))
    let mainAgain = try XCTUnwrap(
      renderPNG(WorktreeCleanChip(chip: .mergedPR(123, base: "main")), size: chipSize, dark: true))
    XCTAssertEqual(main, mainAgain, "前提: 同じチップの描画は決定的（違えば以下の比較が無意味になる）")
    XCTAssertNotEqual(develop, main, "マージ先が画に出ていない")
  }

  func testPendingRowDrawsTheWorkingGlyphInsteadOfACheckbox() throws {
    let ready = try XCTUnwrap(
      WorktreeCleanClassifier.classify([
        WorktreeCleanFacts(
          path: "/wt/x", branch: "feat/x", head: "aaa", track: .gone, openPR: .none,
          status: GitWorktreeStatusCounts(modified: 0, untracked: 0),
          containment: .unmerged(count: 6), operation: .none, submoduleCommits: 0,
          unreferencedCommits: 0)
      ]).first)
    let pending = ready.with(isReady: false)
    XCTAssertTrue(ready.isReady)
    XCTAssertFalse(pending.isReady)

    let readyPNG = try renderOffCursor(ready)
    XCTAssertEqual(readyPNG, try renderOffCursor(ready), "前提: 静止した行の描画は決定的")
    XCTAssertNotEqual(
      try renderOffCursor(pending), readyPNG, "未確定行がチェックボックスのまま描かれている")
  }

  private func renderOffCursor(_ row: CleanRow) throws -> Data {
    let anchor = try XCTUnwrap(
      WorktreeCleanClassifier.classify([
        WorktreeCleanFacts(
          path: "/wt/anchor", branch: "feat/anchor", head: "bbb", track: .gone, openPR: .none,
          status: GitWorktreeStatusCounts(modified: 0, untracked: 0),
          containment: .patchEquivalent(target: "main"), operation: .none, submoduleCommits: 0,
          unreferencedCommits: 0)
      ]).first)
    let model = WorktreeCleanModel()
    model.apply(rows: [anchor, row])
    XCTAssertEqual(model.cursorRow?.id, anchor.id, "前提: カーソルは対象行に無い")
    return try XCTUnwrap(
      renderPNG(WorktreeCleanRow(model: model, row: row), size: size, dark: true))
  }

  private func assertDraws(
    pick: (CleanRow) -> Bool, strip: (CleanRow) -> CleanRow,
    render: ([CleanRow], String) throws -> Data, message: String
  ) throws {
    let rows = DesignSceneFixtures.worktreeCleanOverflowModel().clean.rows
    let target = try XCTUnwrap(
      rows.first { pick($0) && $0.group != .inUse }, "対象の語を持つカーソルを置ける行が fixture に無い")

    let drawn = try render(rows, target.id)
    let stripped = try render(rows.map { $0.id == target.id ? strip($0) : $0 }, target.id)
    let again = try render(rows.map { $0.id == target.id ? strip($0) : $0 }, target.id)

    XCTAssertEqual(stripped, again, "前提: 同じ行の描画は決定的（違えば以下の比較が無意味になる）")
    XCTAssertNotEqual(
      drawn, stripped, "\(message)——分類器が受け皿へ入れても、View が読まなければ画面から消える")
  }

  private func modelWithCursor(on rowID: String, _ rows: [CleanRow]) throws -> WorktreeCleanModel {
    let model = WorktreeCleanModel()
    model.apply(rows: rows)
    let index = try XCTUnwrap(model.selectableRows.firstIndex { $0.id == rowID })
    model.move(index)
    XCTAssertEqual(model.cursorRow?.id, rowID, "前提: 対象の行にカーソルがある")
    return model
  }

  private func previewPNG(_ rows: [CleanRow], _ rowID: String) throws -> Data {
    let model = try modelWithCursor(on: rowID, rows)
    return try XCTUnwrap(renderPNG(WorktreeCleanPreview(model: model), size: size, dark: true))
  }

  private func rowPNG(_ rows: [CleanRow], _ rowID: String) throws -> Data {
    let model = try modelWithCursor(on: rowID, rows)
    let row = try XCTUnwrap(model.rows.first { $0.id == rowID })
    return try XCTUnwrap(
      renderPNG(WorktreeCleanRow(model: model, row: row), size: size, dark: true))
  }
}

extension CleanRow {
  fileprivate func with(
    isReady: Bool? = nil,
    chips: [CleanChip]? = nil, lossNotes: [CleanChip]? = nil, overflowNotes: [CleanChip]? = nil
  ) -> CleanRow {
    CleanRow(
      id: id, name: name, meta: meta, branch: branch, head: head, operation: operation,
      submoduleCommits: submoduleCommits, unreferencedCommits: unreferencedCommits,
      innerWorktrees: innerWorktrees, group: group,
      isReady: isReady ?? self.isReady,
      vocabulary: vocabulary, chips: chips ?? self.chips, lossNotes: lossNotes ?? self.lossNotes,
      overflowNotes: overflowNotes ?? self.overflowNotes,
      canDeleteBranch: canDeleteBranch, deletesBranchImplicitly: deletesBranchImplicitly)
  }
}
