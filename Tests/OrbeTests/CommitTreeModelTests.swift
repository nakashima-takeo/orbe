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
    store.isLive = true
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

  /// `↑↓←→`/`Enter`/`Esc` の移動・開閉・子注記およびさらに表示のスキップ・リピート無視を検証する。
  func testKeyboardNavigationAndExpansion() throws {
    let f = try makeFixture()
    f.model.navigation.delay.schedule = { _, fire in fire() }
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
    f.model.moveRight(isRepeat: false, in: f.model.layout)
    XCTAssertEqual(f.model.selection, .file(oid: f.oid2, path: "b.txt"))

    // 子ファイルで → は無操作。
    f.model.moveRight(isRepeat: false, in: f.model.layout)
    XCTAssertEqual(f.model.selection, .file(oid: f.oid2, path: "b.txt"))

    // Enter で子ファイルを .commit で開く。
    f.model.activateSelection()
    XCTAssertEqual(openedFiles.last?.path, "b.txt")
    XCTAssertEqual(openedFiles.last?.opening, .commit)

    // 子ファイル選択中に親を畳むと選択が親コミットへ戻る。
    f.model.collapse(f.oid2)
    XCTAssertEqual(f.model.selection, .commit(oid: f.oid2))

    // reveal(.file) は閉じていた親を展開して子ファイルを選ぶ。
    XCTAssertTrue(f.model.reveal(.file(oid: f.oid2, path: "dir/c.swift")))
    XCTAssertTrue(f.model.expanded.contains(f.oid2))
    XCTAssertEqual(f.model.selection, .file(oid: f.oid2, path: "dir/c.swift"))

    // 子ファイルで ← を押すと親コミットへ戻る。
    f.model.moveLeft(isRepeat: false)
    XCTAssertEqual(f.model.selection, .commit(oid: f.oid2))

    // 展開済みコミットで ← を押すと畳む。
    f.model.moveLeft(isRepeat: false)
    XCTAssertTrue(f.model.expanded.isEmpty)

    // 空コミット展開時は子注記が出ても ↑↓ で子注記と「さらに表示」を飛ばし末尾で止まる。
    f.model.expand(f.emptyOid)
    pumpMain(
      until: { f.model.layout.items.contains(.childNote(oid: f.emptyOid, kind: .empty)) },
      "空コミット子注記反映")
    f.model.select(.commit(oid: f.oid1))
    f.model.moveSelection(by: 1, isRepeat: false, in: f.model.layout)
    XCTAssertEqual(f.model.selection, .commit(oid: f.emptyOid))
    let beforeEnd = openedCommits.count
    f.model.moveSelection(by: 1, isRepeat: false, in: f.model.layout)
    XCTAssertEqual(f.model.selection, .commit(oid: f.emptyOid), "子注記と「さらに表示」には止まらない")
    XCTAssertEqual(openedCommits.count, beforeEnd, "末尾で止まれば開かない")
    f.model.moveSelection(by: -1, isRepeat: false, in: f.model.layout)
    XCTAssertEqual(f.model.selection, .commit(oid: f.oid1), "↑ でも選択可能行へ戻る")

    // Esc のキーリピートは無視、単発で選択解除。
    f.model.escape(isRepeat: true)
    XCTAssertEqual(f.model.selection, .commit(oid: f.oid1))
    f.model.escape(isRepeat: false)
    XCTAssertNil(f.model.selection)
  }

  /// `↑↓` 長押し（キーリピート）では押し始めと離して窓が閉じた最後の行だけを開き、
  /// 焦点喪失・非表示・Esc で待っている開きを破棄する。
  func testArrowHoldThrottlesOpeningAndDropsWhenAttentionLeaves() throws {
    let f = try makeFixture()
    var fireWindow: (() -> Void)?
    f.model.navigation.delay.schedule = { _, fire in fireWindow = fire }
    var opened: [String] = []
    f.model.onOpenCommit = { oid, _ in opened.append(oid) }
    let source = CommitListSource(model: f.model)

    source.perform(RowListKey(action: .down, isRepeat: false), in: f.model.layout)
    XCTAssertEqual(opened, [f.oid2], "押し始めはすぐ開く")
    fireWindow?()
    source.perform(RowListKey(action: .down, isRepeat: true), in: f.model.layout)
    source.perform(RowListKey(action: .down, isRepeat: true), in: f.model.layout)
    XCTAssertEqual(f.model.selection, .commit(oid: f.emptyOid))
    XCTAssertEqual(opened, [f.oid2], "押し続けている間は開かない")
    source.keyDidRelease()
    XCTAssertEqual(opened, [f.oid2], "離した直後は窓が閉じるまで開かない")
    fireWindow?()
    XCTAssertEqual(
      opened, [f.oid2, f.emptyOid],
      "対: 離して窓が閉じたらその場で最後の行を開く（これが成り立たなくなれば、下の破棄確認の時点も成り立たない）")

    let leaves: [(String, () -> Void)] = [
      ("焦点喪失", { f.model.focusDidChange(false) }),
      ("非表示", { f.model.panelDidHide() }),
      ("Esc", { f.model.escape(isRepeat: false) }),
    ]
    for (label, leave) in leaves {
      f.model.focusDidChange(true)
      f.model.select(.commit(oid: f.oid2))
      source.perform(RowListKey(action: .down, isRepeat: true), in: f.model.layout)
      XCTAssertEqual(f.model.selection, .commit(oid: f.oid1), label)
      leave()
      let count = opened.count
      source.keyDidRelease()
      fireWindow?()
      XCTAssertEqual(opened.count, count, "\(label): 待っていた開きが破棄される")
    }
  }

  /// `trackedOids`・`panelDidHide`・`setCommits` の消えた OID 整理・可変行高・狭幅描画を検証する。
  func testTrackedOidsPruningHeightsAndNarrowDrawing() throws {
    let f = try makeFixture()
    XCTAssertTrue(f.model.hasSelectableRows)
    f.model.expand(f.oid2)
    f.model.setActive(f.oid1, showingList: true)
    XCTAssertEqual(f.model.trackedOids, [f.oid2, f.oid1])

    f.model.expand(f.emptyOid)
    pumpMain(
      until: { f.model.layout.items.contains(.childNote(oid: f.emptyOid, kind: .empty)) },
      "空コミット子注記反映")
    XCTAssertEqual(f.model.layout.heights.count, f.model.layout.items.count)
    let emptyRow = try XCTUnwrap(f.model.layout.index[.commit(oid: f.emptyOid)])
    XCTAssertGreaterThan(
      f.model.layout.heights[0], f.model.layout.heights[emptyRow], "ref 札ありの行は札なしより高い")
    XCTAssertLessThan(
      f.model.layout.heights[emptyRow + 1], f.model.layout.heights[emptyRow], "子注記はコミット行より低い")

    // panelDidHide で焦点と焦点要求を落とす。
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

    // 狭幅を含む描画で帯の幅が負にならず安全に描ける。
    let view = CommitRowView(frame: NSRect(x: 0, y: 0, width: 220, height: 63))
    for item in f.model.layout.items {
      let height = CommitListLayout.height(of: item)
      for width: CGFloat in [0, 12, 30, 120, 240] {
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        XCTAssertGreaterThanOrEqual(view.band.width, 0)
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

extension CommitTreeModelTests {
  /// 先頭注記（250 件超過の `.olderCommits`）は選択不可・高さ 24・直下コミット `isFirst == false`・言語別に描画される。
  func testLeadingNoteLayoutNavigationAndLocalizedDrawing() throws {
    let f = try makeFixture()
    f.model.navigation.delay.schedule = { _, fire in fire() }
    var opened: [String] = []
    f.model.onOpenCommit = { oid, _ in opened.append(oid) }

    f.model.setCommits(f.commits, leadingNote: nil, hasMore: false)
    if case .commit(let first, let isFirst, _, _, _) = f.model.layout.items.first {
      XCTAssertEqual(first.oid, f.oid2)
      XCTAssertTrue(isFirst, "先頭注記が無いときは先頭コミットが isFirst == true")
    } else {
      XCTFail("注記なし時は行 0 が先頭コミット")
    }

    f.model.setCommits(f.commits, leadingNote: .olderCommits(12), hasMore: false)
    XCTAssertEqual(f.model.layout.items.first, .leadingNote(.olderCommits(12)))
    XCTAssertEqual(f.model.layout.heights.first, Theme.Layout.editorCommitMoreRow)
    XCTAssertNil(f.model.layout.id(at: 0), "先頭注記は選択不可")
    if case .commit(let first, let isFirst, _, _, _) = f.model.layout.items[1] {
      XCTAssertEqual(first.oid, f.oid2)
      XCTAssertFalse(isFirst, "先頭注記があるとき先頭コミットは上側へ縦線を引くため isFirst == false")
    } else {
      XCTFail("行 1 は先頭コミット")
    }

    // 先頭注記クリックは無操作、↓ は注記を飛ばして先頭コミットを選び、↑ で注記へ移動しない。
    f.model.click(0, in: f.model.layout)
    XCTAssertNil(f.model.selection)
    XCTAssertTrue(opened.isEmpty)
    f.model.moveSelection(by: 1, isRepeat: false, in: f.model.layout)
    XCTAssertEqual(f.model.selection, .commit(oid: f.oid2))
    let openedAfterDown = opened.count
    f.model.moveSelection(by: -1, isRepeat: false, in: f.model.layout)
    XCTAssertEqual(f.model.selection, .commit(oid: f.oid2), "先頭注記の上で止まる")
    XCTAssertEqual(opened.count, openedAfterDown)

    // CommitRowView が言語ごとにローカライズ描画し、狭幅でも安全に描ける。
    let view = CommitRowView(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
    view.show(.leadingNote(.olderCommits(12)), language: .ja, emoji: nil, now: Date())
    XCTAssertEqual(view.accessibilityLabel(), L10n.format(.editorPrOlderCommitsHidden, .ja, 12))
    view.show(.leadingNote(.olderCommits(12)), language: .en, emoji: nil, now: Date())
    XCTAssertEqual(view.accessibilityLabel(), L10n.format(.editorPrOlderCommitsHidden, .en, 12))
    for width: CGFloat in [0, 16, 220] {
      view.frame = NSRect(x: 0, y: 0, width: width, height: 24)
      let bitmap = try XCTUnwrap(
        NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: max(1, Int(width)), pixelsHigh: 24,
          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
      let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = context
      view.draw(view.bounds)
      NSGraphicsContext.restoreGraphicsState()
    }
  }

  /// `reset()` はデータと間引きだけをクリアし、焦点状態（`isFocused` / `wantsFocus`）には触れない。
  func testResetClearsDataAndNavigationWithoutDroppingFocusState() throws {
    let f = try makeFixture()
    var fireWindow: (() -> Void)?
    f.model.navigation.delay.schedule = { _, fire in fireWindow = fire }
    var opened: [String] = []
    f.model.onOpenCommit = { oid, _ in opened.append(oid) }
    f.model.setCommits(f.commits, leadingNote: .olderCommits(12), hasMore: true)

    // 陽性対照: reset() せずにリピート離上＋窓閉じすると遅延開きが発火する。
    f.model.moveSelection(by: 1, isRepeat: false, in: f.model.layout)
    fireWindow?()
    f.model.moveSelection(by: 1, isRepeat: true, in: f.model.layout)
    f.model.navigation.keyDidRelease()
    fireWindow?()
    XCTAssertEqual(opened, [f.oid2, f.oid1], "対: reset() が無ければ離上＋窓閉じで開く")

    f.model.expand(f.oid2)
    f.model.setActive(f.oid2, showingList: true)
    f.model.focusDidChange(true)
    f.model.requestFocus()
    f.model.moveSelection(by: 1, isRepeat: true, in: f.model.layout)
    let openedBeforeReset = opened.count

    f.model.reset()
    XCTAssertTrue(f.model.commits.isEmpty)
    XCTAssertNil(f.model.leadingNote)
    XCTAssertFalse(f.model.hasMore)
    XCTAssertTrue(f.model.expanded.isEmpty)
    XCTAssertNil(f.model.selection)
    XCTAssertNil(f.model.activeDisplay)
    XCTAssertEqual(f.model.layout, .empty)
    XCTAssertTrue(f.model.isFocused, "reset() は焦点状態を落とさない")
    XCTAssertTrue(f.model.wantsFocus, "reset() は焦点要求を落とさない")

    // 再設定で新たな選択が入っても、reset() 前の未完了な間引きは破棄されており暴発しない。
    f.model.setCommits(f.commits, hasMore: false)
    f.model.select(.commit(oid: f.oid2))
    f.model.navigation.keyDidRelease()
    fireWindow?()
    XCTAssertEqual(opened.count, openedBeforeReset, "reset() は待っていた間引きの開きを破棄する")
  }
}
