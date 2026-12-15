import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 共有コミットツリー（`CommitTreeModel`・`CommitListLayout`・`CommitRowView`）——複数同時展開、クリック・
/// ダブルクリック規則、`↑↓←→`/`Enter`/`Esc` の操作、`trackedOids`・`panelDidHide`・`setCommits` の整理、
/// 可変行高、狭幅での描画安全性。
@MainActor
final class CommitTreeModelTests: OrbeTestCase {
  private struct Fixture {
    let repo: TempGitRepo
    let store: CommitDetailStore
    let model: CommitTreeModel
    let oid1: String
    let oid2: String
    let emptyOid: String
    let commits: [CommitSummary]
  }

  private func makeFixture() throws -> Fixture {
    let repo = try TempGitRepo()
    let oid1 = repo.head()  // a.txt
    try repo.write("b.txt", "b1\nb2\n")
    try repo.write("dir/c.swift", "let x = 1\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "second commit"]).isSuccess)
    let oid2 = repo.head()
    XCTAssertTrue(repo.git(["commit", "--allow-empty", "-qm", "empty commit"]).isSuccess)
    let emptyOid = repo.head()

    let files = repo.files()
    let store = CommitDetailStore(root: repo.root, files: files)
    let model = CommitTreeModel(details: store)
    addTeardownBlock { @MainActor in store.invalidate() }

    let commits = [
      CommitSummary(
        oid: oid2, subject: "second commit", author: "mio", authoredAt: Date(), isMerge: false,
        isUnpushed: true, localBranches: ["main"], remoteBranches: []),
      CommitSummary(
        oid: oid1, subject: "init", author: "mio", authoredAt: Date(), isMerge: false,
        isUnpushed: false, localBranches: [], remoteBranches: ["origin/main"]),
      CommitSummary(
        oid: emptyOid, subject: "empty commit", author: "mio", authoredAt: Date(), isMerge: false,
        isUnpushed: false),
    ]
    model.setCommits(commits, hasMore: true)
    return Fixture(
      repo: repo, store: store, model: model, oid1: oid1, oid2: oid2, emptyOid: emptyOid,
      commits: commits)
  }

  private struct OpenedFile: Equatable {
    let oid: String
    let path: String
    let opening: ScmPanel.Opening
  }

  /// 複数コミットの同時展開、一覧表示中の再クリックによる折りたたみ、個別表示中の親クリックによる一覧復帰、
  /// 子ファイル行のみのダブルクリックを検証する。
  func testClickAndDoubleClickRulesAndMultiExpansion() throws {
    let f = try makeFixture()
    var openedCommits: [(String, ScmPanel.Opening)] = []
    var openedFiles: [OpenedFile] = []
    var moreClicks = 0
    f.model.onOpenCommit = { oid, opening in
      openedCommits.append((oid, opening))
      f.model.setActive(oid, showingList: true)
    }
    f.model.onOpenFile = { oid, file, opening in
      openedFiles.append(OpenedFile(oid: oid, path: file.path, opening: opening))
      f.model.setActive(oid, showingList: false)
    }
    f.model.onShowMore = { moreClicks += 1 }

    // 1 つ目のコミットをクリック → 展開＋読み込み＋一覧表示。
    f.model.click(0, in: f.model.layout)
    pumpMain(until: { f.store.detail(oid: f.oid2) != nil }, "oid2 読み込み")
    pumpMain(until: { f.model.layout.index[.file(oid: f.oid2, path: "b.txt")] != nil }, "子行反映")
    XCTAssertTrue(f.model.expanded.contains(f.oid2))
    XCTAssertEqual(openedCommits.count, 1)

    // 2 つ目のコミットをクリック → 両方展開されたまま。
    let oid1Row = try XCTUnwrap(f.model.layout.index[.commit(oid: f.oid1)])
    f.model.click(oid1Row, in: f.model.layout)
    pumpMain(until: { f.store.detail(oid: f.oid1) != nil }, "oid1 読み込み")
    pumpMain(until: { f.model.layout.index[.file(oid: f.oid1, path: "a.txt")] != nil }, "oid1 子行")
    XCTAssertEqual(f.model.expanded, [f.oid2, f.oid1], "他コミットの展開を維持する")

    // 一覧表示中の同じコミット（oid1）を再クリック → 畳むが本体は開き直さない。
    let oid1RowBeforeCollapse = try XCTUnwrap(f.model.layout.index[.commit(oid: f.oid1)])
    f.model.click(oid1RowBeforeCollapse, in: f.model.layout)
    XCTAssertEqual(f.model.expanded, [f.oid2])
    XCTAssertEqual(f.model.selection, .commit(oid: f.oid1))
    XCTAssertEqual(openedCommits.count, 2, "折りたたみ時に onOpenCommit を呼ばない")

    // 親コミット行のダブルクリックは無操作。
    f.model.doubleClick(0, in: f.model.layout)
    XCTAssertEqual(openedCommits.count, 2)
    XCTAssertTrue(openedFiles.isEmpty)

    // 子ファイル行クリック → 個別 (.browse)、ダブルクリック → 個別 (.commit)。
    let fileRow = try XCTUnwrap(f.model.layout.index[.file(oid: f.oid2, path: "b.txt")])
    f.model.click(fileRow, in: f.model.layout)
    f.model.doubleClick(fileRow, in: f.model.layout)
    XCTAssertEqual(openedFiles.map(\.path), ["b.txt", "b.txt"])
    XCTAssertEqual(openedFiles.map(\.opening), [.browse, .commit])

    // 個別表示中に親コミット（oid2）をクリック → 畳まずに一覧表示へ戻る。
    f.model.click(0, in: f.model.layout)
    XCTAssertTrue(f.model.expanded.contains(f.oid2), "個別表示中の親クリックは畳まない")
    XCTAssertEqual(openedCommits.last?.0, f.oid2)

    // 「さらに表示」クリック。
    let moreRow = f.model.layout.items.count - 1
    f.model.click(moreRow, in: f.model.layout)
    XCTAssertEqual(moreClicks, 1)
  }

  /// `↑↓←→`/`Enter`/`Esc` の移動・開閉・間引き・リピート無視を検証する。
  func testKeyboardNavigationAndExpansion() throws {
    let f = try makeFixture()
    var openedCommits: [(String, ScmPanel.Opening)] = []
    var openedFiles: [OpenedFile] = []
    f.model.onOpenCommit = { openedCommits.append(($0, $1)) }
    f.model.onOpenFile = { openedFiles.append(OpenedFile(oid: $0, path: $1.path, opening: $2)) }

    // 未選択から ↓ で先頭を選択し、自動展開せずに本体を開く。
    f.model.moveSelection(by: 1, isRepeat: false, in: f.model.layout)
    XCTAssertEqual(f.model.selection, .commit(oid: f.oid2))
    XCTAssertTrue(f.model.expanded.isEmpty, "↑↓ は自動展開しない")
    XCTAssertEqual(openedCommits.count, 1)

    // → で未展開コミットを展開（選択はコミット行のまま）。
    f.model.moveRight(isRepeat: false, in: f.model.layout)
    XCTAssertEqual(f.model.expanded, [f.oid2])
    XCTAssertEqual(f.model.selection, .commit(oid: f.oid2))
    pumpMain(until: { f.model.layout.index[.file(oid: f.oid2, path: "b.txt")] != nil }, "子ファイル展開")

    // 展開済みで → を押すと最初の子ファイルへ移動。
    f.model.navigation.drop()
    f.model.moveRight(isRepeat: false, in: f.model.layout)
    XCTAssertEqual(f.model.selection, .file(oid: f.oid2, path: "b.txt"))

    // 子ファイルで → は無操作。
    f.model.moveRight(isRepeat: false, in: f.model.layout)
    XCTAssertEqual(f.model.selection, .file(oid: f.oid2, path: "b.txt"))

    // Enter で子ファイルを .commit で開く。
    f.model.activateSelection()
    XCTAssertEqual(openedFiles.last?.path, "b.txt")
    XCTAssertEqual(openedFiles.last?.opening, .commit)

    // 子ファイルで ← を押すと親コミットへ戻る。
    f.model.moveLeft(isRepeat: false)
    XCTAssertEqual(f.model.selection, .commit(oid: f.oid2))

    // 展開済みコミットで ← を押すと畳む。
    f.model.moveLeft(isRepeat: false)
    XCTAssertTrue(f.model.expanded.isEmpty)

    // Esc のキーリピートは無視、単発で選択解除。
    f.model.escape(isRepeat: true)
    XCTAssertEqual(f.model.selection, .commit(oid: f.oid2))
    f.model.escape(isRepeat: false)
    XCTAssertNil(f.model.selection)
  }

  /// `trackedOids`・`panelDidHide`・`setCommits` の消えた OID 整理・レイアウト高さ・狭幅描画を検証する。
  func testTrackedOidsHidePruningHeightsAndDrawing() throws {
    let f = try makeFixture()
    XCTAssertTrue(f.model.hasSelectableRows)
    f.model.expand(f.oid2)
    f.model.setActive(f.oid1, showingList: true)
    XCTAssertEqual(f.model.trackedOids, [f.oid2, f.oid1])

    // 空コミット展開時は子注記（高さ 20）が出て ↑↓ で飛ばされる。
    f.model.expand(f.emptyOid)
    pumpMain(until: { f.store.detail(oid: f.emptyOid) != nil }, "空コミット詳細")
    pumpMain(
      until: { f.model.layout.items.contains(.childNote(oid: f.emptyOid, kind: .empty)) },
      "空コミット子注記反映")
    XCTAssertEqual(
      f.model.layout.heights[0], Theme.Layout.editorCommitRowWithRefsHeight, "ref 札ありは 63pt")
    let emptyRow = try XCTUnwrap(f.model.layout.index[.commit(oid: f.emptyOid)])
    XCTAssertEqual(
      f.model.layout.heights[emptyRow], Theme.Layout.editorCommitRowHeight, "ref 札なしは 44pt")
    XCTAssertEqual(
      f.model.layout.heights[emptyRow + 1], Theme.Layout.editorCommitChildRow, "子注記は 20pt")
    XCTAssertEqual(
      f.model.layout.heights.last, Theme.Layout.editorCommitMoreRow, "さらに表示は 24pt")

    // panelDidHide で焦点・間引きを落とす。
    f.model.requestFocus()
    f.model.focusDidChange(true)
    f.model.panelDidHide()
    XCTAssertFalse(f.model.isFocused)
    XCTAssertFalse(f.model.wantsFocus)

    // 一覧更新で消えた OID は expanded / selection / activeDisplay から落ちる。
    f.model.select(.commit(oid: f.emptyOid))
    f.model.setCommits([f.commits[0]], hasMore: false)
    XCTAssertEqual(f.model.expanded, [f.oid2])
    XCTAssertNil(f.model.selection)
    XCTAssertNil(f.model.activeOid)

    // 狭幅を含む描画が落ちないことを確認。
    let view = CommitRowView(frame: NSRect(x: 0, y: 0, width: 220, height: 63))
    for item in f.model.layout.items {
      let height = CommitListLayout.height(of: item)
      for width: CGFloat in [0, 12, 30, 120, 240] {
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        view.isSelected = true
        view.pointer = NSPoint(x: width / 2, y: height / 2)
        view.show(item, language: .ja, emoji: nil, now: Date())
        let bitmap = try XCTUnwrap(
          NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: max(1, Int(width)), pixelsHigh: Int(height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        view.draw(view.bounds)
        NSGraphicsContext.restoreGraphicsState()
      }
    }
  }
}
