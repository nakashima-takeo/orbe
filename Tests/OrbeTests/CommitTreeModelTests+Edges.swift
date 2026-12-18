import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// コミットツリーの境界条件——`hasMore`・末尾 `isLast`・先頭注記・`reset()`・ref 札の幅予算打ち切り。
extension CommitTreeModelTests {
  /// `hasMore` の真偽で末尾 `.more` の有無と末尾コミットの `isLast` が切り替わる。
  func testHasMoreControlsMoreItemAndTailIsLast() throws {
    let f = try makeFixture()

    f.model.setCommits(f.commits, leadingNote: nil, hasMore: true)
    XCTAssertEqual(f.model.layout.items.last, .more, "hasMore == true では末尾に .more が付く")
    if case .commit(let tail, _, let isLast, _, _) = f.model.layout.items[f.commits.count - 1] {
      XCTAssertEqual(tail.oid, f.emptyOid)
      XCTAssertFalse(isLast, "hasMore == true では末尾コミットの下へ縦線を伸ばすため isLast == false")
    } else {
      XCTFail("hasMore == true の末尾直前は末尾コミット")
    }

    f.model.setCommits(f.commits, leadingNote: nil, hasMore: false)
    XCTAssertFalse(f.model.layout.items.contains(.more), "hasMore == false では .more を出さない")
    if case .commit(let tail, _, let isLast, _, _) = f.model.layout.items.last {
      XCTAssertEqual(tail.oid, f.emptyOid)
      XCTAssertTrue(isLast, "hasMore == false では末尾コミットが isLast == true")
    } else {
      XCTFail("hasMore == false の末尾は末尾コミット")
    }
  }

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
    XCTAssertEqual(f.model.layout.heights.first, Theme.Layout.editorCommitListMoreRow)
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

  /// 多数の ref を持つコミットでも `CommitRowView.makeContent` がサイドバー最大幅の予算で打ち切り、
  /// 先頭 1 件は長大でも必ず残すことを検証する。
  func testRefBudgetTruncatesManyBranchesWhileKeepingFirst() {
    let local = (1...60).map { "feature/branch-\($0)" }
    let remote = (1...60).map { "origin/release-\($0)" }
    let many = CommitSummary(
      oid: "1111111111111111111111111111111111111111", subject: "many refs", author: "mio",
      authoredAt: nil, isMerge: false, isUnpushed: false, localBranches: local,
      remoteBranches: remote)
    let manyItem = CommitListLayout.Item.commit(
      many, isFirst: true, isLast: true, isExpanded: false, isActive: false)
    guard
      case .commit(let manyContent) = CommitRowView.makeContent(
        manyItem, meta: "1111111 · mio", language: .ja, emoji: nil)
    else { return XCTFail(".commit コンテンツが返る") }
    XCTAssertGreaterThan(manyContent.refs.count, 1)
    XCTAssertLessThan(manyContent.refs.count, local.count + remote.count, "幅予算を超えた ref は生成を打ち切る")
    XCTAssertTrue(manyContent.refs.first?.isLocal == true, "localBranches から順に組む")

    let hugeFirst = CommitSummary(
      oid: "2222222222222222222222222222222222222222", subject: "huge ref", author: "mio",
      authoredAt: nil, isMerge: false, isUnpushed: false,
      localBranches: [String(repeating: "very-long-branch-name-", count: 10), "second"],
      remoteBranches: ["origin/third"])
    let hugeItem = CommitListLayout.Item.commit(
      hugeFirst, isFirst: true, isLast: true, isExpanded: false, isActive: false)
    guard
      case .commit(let hugeContent) = CommitRowView.makeContent(
        hugeItem, meta: "2222222 · mio", language: .ja, emoji: nil)
    else { return XCTFail(".commit コンテンツが返る") }
    XCTAssertEqual(hugeContent.refs.count, 1, "先頭 1 件は最大幅を超えても必ず保持し 2 件目以降を打ち切る")
    XCTAssertTrue(hugeContent.refs[0].isLocal)
  }
}
