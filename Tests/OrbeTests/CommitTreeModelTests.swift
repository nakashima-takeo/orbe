import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class CommitTreeModelTests: OrbeTestCase {
  struct Fixture {
    let repo: TempGitRepo
    let store: CommitDetailStore
    let model: CommitTreeModel
    let oid1: String
    let oid2: String
    let emptyOid: String
    let commits: [CommitSummary]
  }

  func makeFixture() throws -> Fixture {
    let repo = try TempGitRepo()
    let oid1 = repo.head()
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

    f.model.click(0, in: f.model.layout)
    pumpMain(until: { f.store.detail(oid: f.oid2) != nil }, "oid2 読み込み")
    pumpMain(until: { f.model.layout.index[.file(oid: f.oid2, path: "b.txt")] != nil }, "子行反映")
    XCTAssertTrue(f.model.expanded.contains(f.oid2))
    XCTAssertEqual(openedCommits.count, 1)

    let oid1Row = try XCTUnwrap(f.model.layout.index[.commit(oid: f.oid1)])
    f.model.click(oid1Row, in: f.model.layout)
    pumpMain(until: { f.store.detail(oid: f.oid1) != nil }, "oid1 読み込み")
    pumpMain(until: { f.model.layout.index[.file(oid: f.oid1, path: "a.txt")] != nil }, "oid1 子行")
    XCTAssertEqual(f.model.expanded, [f.oid2, f.oid1], "他コミットの展開を維持する")

    let oid1RowBeforeCollapse = try XCTUnwrap(f.model.layout.index[.commit(oid: f.oid1)])
    f.model.click(oid1RowBeforeCollapse, in: f.model.layout)
    XCTAssertEqual(f.model.expanded, [f.oid2])
    XCTAssertEqual(f.model.selection, .commit(oid: f.oid1))
    XCTAssertEqual(openedCommits.count, 2, "折りたたみ時に onOpenCommit を呼ばない")

    f.model.doubleClick(0, in: f.model.layout)
    XCTAssertEqual(openedCommits.count, 2)
    XCTAssertTrue(openedFiles.isEmpty)

    let fileRow = try XCTUnwrap(f.model.layout.index[.file(oid: f.oid2, path: "b.txt")])
    f.model.click(fileRow, in: f.model.layout)
    f.model.doubleClick(fileRow, in: f.model.layout)
    XCTAssertEqual(openedFiles.map(\.path), ["b.txt", "b.txt"])
    XCTAssertEqual(openedFiles.map(\.opening), [.browse, .commit])

    f.model.click(0, in: f.model.layout)
    XCTAssertTrue(f.model.expanded.contains(f.oid2), "個別表示中の親クリックは畳まない")
    XCTAssertEqual(openedCommits.last?.0, f.oid2)

    let moreRow = f.model.layout.items.count - 1
    f.model.click(moreRow, in: f.model.layout)
    XCTAssertEqual(moreClicks, 1)
  }

  func testKeyboardNavigationAndExpansion() throws {
    let f = try makeFixture()
    f.model.navigation.delay.schedule = { _, fire in fire() }
    var openedCommits: [(String, ScmPanel.Opening)] = []
    var openedFiles: [OpenedFile] = []
    f.model.onOpenCommit = { openedCommits.append(($0, $1)) }
    f.model.onOpenFile = { openedFiles.append(OpenedFile(oid: $0, path: $1.path, opening: $2)) }

    f.model.moveSelection(by: 1, isRepeat: false, in: f.model.layout)
    XCTAssertEqual(f.model.selection, .commit(oid: f.oid2))
    XCTAssertTrue(f.model.expanded.isEmpty, "↑↓ は自動展開しない")
    XCTAssertEqual(openedCommits.count, 1)

    f.model.moveRight(isRepeat: false, in: f.model.layout)
    XCTAssertEqual(f.model.expanded, [f.oid2])
    XCTAssertEqual(f.model.selection, .commit(oid: f.oid2))
    pumpMain(until: { f.model.layout.index[.file(oid: f.oid2, path: "b.txt")] != nil }, "子ファイル展開")

    f.model.moveRight(isRepeat: false, in: f.model.layout)
    XCTAssertEqual(f.model.selection, .file(oid: f.oid2, path: "b.txt"))

    f.model.moveRight(isRepeat: false, in: f.model.layout)
    XCTAssertEqual(f.model.selection, .file(oid: f.oid2, path: "b.txt"))

    f.model.activateSelection()
    XCTAssertEqual(openedFiles.last?.path, "b.txt")
    XCTAssertEqual(openedFiles.last?.opening, .commit)

    f.model.collapse(f.oid2)
    XCTAssertEqual(f.model.selection, .commit(oid: f.oid2))

    XCTAssertTrue(f.model.reveal(.file(oid: f.oid2, path: "dir/c.swift")))
    XCTAssertTrue(f.model.expanded.contains(f.oid2))
    XCTAssertEqual(f.model.selection, .file(oid: f.oid2, path: "dir/c.swift"))

    f.model.moveLeft(isRepeat: false)
    XCTAssertEqual(f.model.selection, .commit(oid: f.oid2))

    f.model.moveLeft(isRepeat: false)
    XCTAssertTrue(f.model.expanded.isEmpty)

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

    f.model.escape(isRepeat: true)
    XCTAssertEqual(f.model.selection, .commit(oid: f.oid1))
    f.model.escape(isRepeat: false)
    XCTAssertNil(f.model.selection)
  }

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

  func testTrackedOidsPruningHeightsAndNarrowDrawing() throws {
    let f = try makeFixture()
    XCTAssertTrue(f.model.hasSelectableRows)
    f.model.expand(f.oid2)
    f.model.setActive(f.oid1, showingList: true)
    XCTAssertEqual(f.model.trackedOids, [f.oid2, f.oid1])

    f.model.expand(f.emptyOid)
    pumpMain(
      until: {
        f.model.layout.index[.file(oid: f.oid2, path: "b.txt")] != nil
          && f.model.layout.items.contains(.childNote(oid: f.emptyOid, kind: .empty))
      },
      "oid2 の子ファイル行と空コミット子注記の両方が反映される")
    XCTAssertEqual(f.model.layout.heights.count, f.model.layout.items.count)
    let emptyRow = try XCTUnwrap(f.model.layout.index[.commit(oid: f.emptyOid)])
    XCTAssertGreaterThan(
      f.model.layout.heights[0], f.model.layout.heights[emptyRow], "ref 札ありの行は札なしより高い")
    XCTAssertLessThan(
      f.model.layout.heights[emptyRow + 1], f.model.layout.heights[emptyRow], "子注記はコミット行より低い")

    let allItems = f.model.layout.items
    XCTAssertTrue(
      allItems.contains {
        if case .file(oid: f.oid2, _) = $0 { return true }
        return false
      }, "前提: 子ファイル行を含む")
    XCTAssertTrue(allItems.contains(.childNote(oid: f.emptyOid, kind: .empty)), "前提: 空子注記を含む")
    XCTAssertEqual(allItems.last, .more, "前提: hasMore == true の末尾は .more")
    let view = CommitRowView(frame: NSRect(x: 0, y: 0, width: 220, height: 63))
    for item in allItems {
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

    f.model.requestFocus()
    f.model.focusDidChange(true)
    f.model.panelDidHide()
    XCTAssertFalse(f.model.isFocused)
    XCTAssertFalse(f.model.wantsFocus)

    f.model.select(.commit(oid: f.emptyOid))
    f.model.setCommits([f.commits[0]], hasMore: false)
    XCTAssertEqual(f.model.expanded, [f.oid2])
    XCTAssertNil(f.model.selection)
    XCTAssertNil(f.model.activeOid)
  }
}
