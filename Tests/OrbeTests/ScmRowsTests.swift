import XCTest

@testable import Orbe

final class ScmRowsTests: OrbeTestCase {
  private func entry(
    _ staged: GitStatus.Change?, _ unstaged: GitStatus.Change?, from original: String? = nil
  ) -> GitStatus.Entry {
    GitStatus.Entry(staged: staged, unstaged: unstaged, originalPath: original)
  }

  private let status = GitStatus(
    entries: [
      "src/b.swift": GitStatus.Entry(staged: .added, unstaged: .modified),
      "src/a10.swift": GitStatus.Entry(staged: nil, unstaged: .modified),
      "src/a2.swift": GitStatus.Entry(staged: nil, unstaged: .deleted, workingTree: .absent),
      "conflict.txt": GitStatus.Entry(staged: .unmerged, unstaged: .unmerged),
      "cached.txt": GitStatus.Entry(staged: .deleted, unstaged: .untracked),
      "new.txt": GitStatus.Entry(staged: nil, unstaged: .untracked),
      "moved.txt": GitStatus.Entry(staged: .renamed, unstaged: nil, originalPath: "old.txt"),
      "gone.txt": GitStatus.Entry(staged: .deleted, unstaged: nil, workingTree: .absent),
    ], untrackedDirectories: [],
    branch: GitStatus.Branch(name: "main", commit: "abc", upstream: nil), stagedVersions: [:])

  func testSectionsBadgesAndOrder() {
    let changes = ScmChanges.build(status)
    XCTAssertEqual(
      changes.staged.map(\.path), ["cached.txt", "gone.txt", "moved.txt", "src/b.swift"])
    XCTAssertEqual(
      changes.changes.map(\.path),
      ["cached.txt", "conflict.txt", "new.txt", "src/a2.swift", "src/a10.swift", "src/b.swift"])
    let staged = Dictionary(uniqueKeysWithValues: changes.staged.map { ($0.path, $0) })
    let unstaged = Dictionary(uniqueKeysWithValues: changes.changes.map { ($0.path, $0) })
    XCTAssertEqual(staged["src/b.swift"]?.badge, .added)
    XCTAssertEqual(unstaged["src/b.swift"]?.badge, .modified)
    XCTAssertEqual(unstaged["conflict.txt"]?.badge, .conflicted)
    XCTAssertEqual(unstaged["new.txt"]?.badge, .untracked)
    XCTAssertEqual(unstaged["src/a2.swift"]?.badge, .deleted)
    XCTAssertEqual(
      staged["moved.txt"]?.row, GitStatus.Row(path: "moved.txt", originalPath: "old.txt"))
    XCTAssertEqual(unstaged["new.txt"]?.discardMovesToTrash, true)
    XCTAssertEqual(unstaged["cached.txt"]?.discardMovesToTrash, true)
    XCTAssertEqual(unstaged["src/a2.swift"]?.discardMovesToTrash, false)
    XCTAssertEqual(changes.count, 8, "両方の区分に出るファイルは 1 つに数える")
    XCTAssertEqual(ScmChanges.count(status), changes.count)
  }

  func testAllColumnDerivesBadgesFromHeadAndWorktree() {
    let zero = String(repeating: "0", count: 40)
    func line(_ xy: String, _ modes: String, _ path: String) -> String {
      "1 \(xy) N... \(modes) \(zero) \(zero) \(path)"
    }
    func conflict(_ xy: String, _ modes: String, _ path: String) -> String {
      "u \(xy) N... \(modes) \(zero) \(zero) \(zero) \(path)"
    }
    let tokens = [
      line("AM", "000000 100644 100644", "am.txt"),
      line("AD", "000000 100644 000000", "ad.txt"),
      line("D.", "100644 000000 000000", "du.txt"), "? du.txt",
      line(".A", "000000 100644 100644", "intent.txt"),
      line("A.", "000000 100644 100644", "added.txt"),
      "? untracked.txt",
      line("MD", "100644 100644 000000", "md.txt"),
      line("MM", "100644 100644 100644", "mm.txt"),
      "2 RM N... 100644 100644 100644 \(zero) \(zero) R100 rm.txt", "old.txt",
      conflict("DD", "100644 000000 000000 000000", "conflict-dd.txt"),
      conflict("AA", "000000 100644 100644 100644", "conflict-aa.txt"),
    ]
    let parsed = GitStatus.parse(Data((tokens.joined(separator: "\u{0}") + "\u{0}").utf8))
    let changes = ScmChanges.build(parsed)
    XCTAssertEqual(changes.count, 11)
    XCTAssertEqual(ScmChanges.count(parsed), 11)
    let badges = Dictionary(uniqueKeysWithValues: changes.all.map { ($0.path, $0.badge) })
    XCTAssertEqual(
      badges,
      [
        "am.txt": .added, "ad.txt": .deleted, "du.txt": .modified, "intent.txt": .added,
        "added.txt": .added, "untracked.txt": .untracked, "md.txt": .deleted, "mm.txt": .modified,
        "rm.txt": .modified, "conflict-dd.txt": .conflicted, "conflict-aa.txt": .conflicted,
      ])
    XCTAssertEqual(changes.file(inAll: "ad.txt")?.opensAsFile, false)
    XCTAssertEqual(changes.file(inAll: "du.txt")?.opensAsFile, true)
    XCTAssertEqual(changes.file(inAll: "rm.txt")?.row.originalPath, "old.txt")
    XCTAssertNil(changes.file(inAll: "missing.txt"))
  }

  func testAllChangesSetHashStaysUnchangedWhenStagingDoesNotChangeTheFileSet() {
    let before = ScmChanges.build(
      GitStatus(
        entries: [
          "a.txt": entry(nil, .modified),
          "b.txt": entry(nil, .modified),
        ], untrackedDirectories: [], branch: nil, stagedVersions: [:]))
    let afterStage = ScmChanges.build(
      GitStatus(
        entries: [
          "a.txt": entry(.modified, nil),
          "b.txt": entry(nil, .modified),
        ], untrackedDirectories: [], branch: nil, stagedVersions: [:]))
    XCTAssertEqual(
      before.fileSetKey(for: .allChanges), afterStage.fileSetKey(for: .allChanges),
      "集合が変わらなければ同じハッシュ")
    XCTAssertNotEqual(
      before.fileSetKey(for: .section(.staged)), afterStage.fileSetKey(for: .section(.staged)))
    XCTAssertNotEqual(
      before.fileSetKey(for: .section(.changes)), afterStage.fileSetKey(for: .section(.changes)))

    let added = ScmChanges.build(
      GitStatus(
        entries: [
          "a.txt": entry(.modified, nil),
          "b.txt": entry(nil, .modified),
          "c.txt": entry(nil, .untracked),
        ], untrackedDirectories: [], branch: nil, stagedVersions: [:]))
    let removed = ScmChanges.build(
      GitStatus(
        entries: ["b.txt": entry(nil, .modified)],
        untrackedDirectories: [], branch: nil, stagedVersions: [:]))
    XCTAssertNotEqual(
      before.fileSetKey(for: .allChanges), added.fileSetKey(for: .allChanges),
      "ファイルが増えればハッシュが変わる")
    XCTAssertNotEqual(
      before.fileSetKey(for: .allChanges), removed.fileSetKey(for: .allChanges),
      "ファイルが減ればハッシュが変わる")
  }

  func testOnlyRowsThatAreFilesInTheWorkingTreeOpenAsFiles() {
    let zero = String(repeating: "0", count: 40)
    func line(_ xy: String, _ sub: String, _ modes: String, _ path: String) -> String {
      "1 \(xy) \(sub) \(modes) \(zero) \(zero) \(path)"
    }
    func conflict(_ xy: String, _ modes: String, _ path: String) -> String {
      "u \(xy) N... \(modes) \(zero) \(zero) \(zero) \(path)"
    }
    let tokens = [
      conflict("DD", "100644 000000 000000 000000", "both-deleted.txt"),
      conflict("UU", "100644 100644 100644 000000", "deleted-in-conflict.txt"),
      conflict("UU", "100644 100644 100644 100644", "conflict.txt"),
      "2 RD N... 100644 100644 000000 \(zero) \(zero) R100 moved.txt", "old.txt",
      line(".T", "N...", "100644 100644 120000", "link"),
      line("A.", "S...", "000000 160000 160000", "added-sub"),
      line(".M", "SC..", "160000 160000 160000", "moved-sub"),
      line("MT", "S...", "160000 160000 100644", "sub-as-file"),
      line("D.", "N...", "100644 000000 000000", "cached.txt"), "? cached.txt",
    ]
    let status = GitStatus.parse(Data((tokens.joined(separator: "\u{0}") + "\u{0}").utf8))
    let changes = ScmChanges.build(status)
    let opens = { (files: [ScmChanges.File]) in
      Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0.opensAsFile) })
    }
    XCTAssertEqual(
      opens(changes.changes),
      [
        "both-deleted.txt": false, "deleted-in-conflict.txt": false, "conflict.txt": true,
        "moved.txt": false, "link": true, "moved-sub": false, "sub-as-file": true,
        "cached.txt": true,
      ])
    XCTAssertEqual(
      opens(changes.staged),
      ["moved.txt": false, "added-sub": false, "sub-as-file": true, "cached.txt": true])
  }

  @MainActor
  func testIntentToAddRowsGoToTheTrashAndTheGateCountsThem() {
    let changes = ScmChanges.build(
      GitStatus(
        entries: [
          "intended.txt": entry(nil, .added), "new.txt": entry(nil, .untracked),
          "renamed.txt": entry(nil, .renamed, from: "old.txt"), "a.txt": entry(.added, .modified),
          "gone.txt": entry(nil, .deleted),
        ], untrackedDirectories: [], branch: nil, stagedVersions: [:]))
    let files = Dictionary(uniqueKeysWithValues: changes.changes.map { ($0.path, $0) })
    XCTAssertEqual(
      changes.changes.filter(\.discardMovesToTrash).map(\.path),
      ["intended.txt", "new.txt", "renamed.txt"])
    let pick = { (paths: [String]) in paths.compactMap { files[$0] } }
    XCTAssertFalse(ScmDiscardGate.needsConfirmation(pick(["intended.txt", "new.txt"])))
    XCTAssertTrue(ScmDiscardGate.needsConfirmation(pick(["renamed.txt"])), "元パスは戻す")
    XCTAssertTrue(ScmDiscardGate.needsConfirmation(pick(["intended.txt", "a.txt"])))
    XCTAssertTrue(ScmDiscardGate.needsConfirmation(pick(["gone.txt"])), "消えた intent-to-add は戻す")
    let many = ScmDiscardGate.confirmation(
      pick(["intended.txt", "renamed.txt", "a.txt"]), language: .en)
    XCTAssertTrue(many.message.hasSuffix(" 2 files go to the Trash."), many.message)
    let one = ScmDiscardGate.confirmation(pick(["intended.txt", "a.txt"]), language: .en)
    XCTAssertTrue(one.message.hasSuffix(" 1 file goes to the Trash."), one.message)
  }

  func testBulkRowsLeaveOutConflictsAndSubmodulesGitDoesNotChange() {
    let changes = ScmChanges.build(
      GitStatus(
        entries: [
          "a.txt": entry(nil, .modified), "conflict.txt": entry(.unmerged, .unmerged),
          "content": GitStatus.Entry(staged: nil, unstaged: .modified, unstagedSubmodule: .content),
          "moved": GitStatus.Entry(
            staged: nil, unstaged: .modified, unstagedSubmodule: .commit(dirty: false)),
        ], untrackedDirectories: [], branch: nil, stagedVersions: [:]))
    XCTAssertEqual(changes.changes.map(\.path), ["a.txt", "conflict.txt", "content", "moved"])
    XCTAssertEqual(changes.committable.map(\.path), ["a.txt", "moved"])
    XCTAssertEqual(changes.discardable.map(\.path), ["a.txt"])
  }

  @MainActor
  func testARowRedrawnWithOnlyItsButtonsChangedShowsTheNewButtons() {
    let view = ScmRowView(frame: NSRect(x: 0, y: 0, width: 300, height: 22))
    view.isSelected = true
    func enabled(_ submodule: GitStatus.SubmoduleChange?) -> [Bool] {
      let file = ScmChanges.File(
        row: GitStatus.Row(path: "sub", originalPath: nil), badge: .modified,
        opensAsFile: true, discardMovesToTrash: false, submodule: submodule)
      view.show(.file(.changes, file), language: .en, emoji: nil)
      guard case .file(let content) = view.content else { return [] }
      let drawn = content.buttons.map(\.isEnabled)
      XCTAssertEqual(
        view.buttonRects().compactMap {
          view.control(at: NSPoint(x: $0.1.midX, y: $0.1.midY))?.isEnabled
        }, drawn, "列が部品の位置から読み取る可否")
      return drawn
    }
    XCTAssertEqual(enabled(.content), [false, false], "破棄・ステージ")
    XCTAssertEqual(enabled(.commit(dirty: false)), [false, true])
    XCTAssertEqual(enabled(nil), [true, true])
    XCTAssertEqual(enabled(.content), [false, false])
  }

  @MainActor
  func testBulkButtonsOfTheChangesHeaderAreDisabledWithoutRowsToTake() {
    let view = ScmRowView(frame: .zero)
    func enabled(_ entries: [String: GitStatus.Entry]) -> [Bool] {
      let changes = ScmChanges.build(
        GitStatus(entries: entries, untrackedDirectories: [], branch: nil, stagedVersions: [:]))
      let layout = ScmLayout.build(changes, filter: "")
      guard let row = layout.index[.section(.changes)] else { return [] }
      view.show(layout.items[row], language: .en, emoji: nil)
      guard case .header(let header) = view.content else { return [] }
      return header.buttons.map(\.isEnabled)
    }
    let conflict = entry(.unmerged, .unmerged)
    let content = GitStatus.Entry(staged: nil, unstaged: .modified, unstagedSubmodule: .content)
    let moved = GitStatus.Entry(
      staged: nil, unstaged: .modified, unstagedSubmodule: .commit(dirty: false))
    XCTAssertEqual(enabled(["c.txt": conflict, "sub": content]), [false, false], "すべて破棄・すべてステージ")
    XCTAssertEqual(enabled(["c.txt": conflict, "sub": moved]), [false, true])
    XCTAssertEqual(enabled(["c.txt": conflict, "a.txt": entry(nil, .modified)]), [true, true])
  }

  func testBothHeadersAlwaysShowAndRowlessSectionsGetANote() {
    let srcEntries = status.entries.filter { $0.key.hasPrefix("src/") }.mapValues {
      GitStatus.Entry(
        staged: nil, unstaged: $0.unstaged, originalPath: $0.originalPath,
        unstagedSubmodule: $0.unstagedSubmodule, workingTree: $0.workingTree, head: $0.head)
    }
    let changes = ScmChanges.build(
      GitStatus(entries: srcEntries, untrackedDirectories: [], branch: nil, stagedVersions: [:]))
    func rows(_ layout: ScmLayout) -> [ScmLayout.Item] { layout.items }
    let file = { (path: String) in
      ScmLayout.Item.file(.changes, changes.changes.first { $0.path == path }!)
    }
    let layout = ScmLayout.build(changes, filter: "")
    let bulk = ScmLayout.Bulk(changes)
    XCTAssertEqual(
      rows(layout),
      [
        .allChanges(count: 3),
        .header(.staged, count: 0, bulk: bulk), .note(.staged, .empty),
        .header(.changes, count: 3, bulk: bulk),
        file("src/a2.swift"), file("src/a10.swift"), file("src/b.swift"),
      ])
    XCTAssertEqual(layout.id(at: 0), .allChanges)
    XCTAssertNil(layout.id(at: 2), "注記の行は選べない")
    XCTAssertNil(layout.index.first { $0.value == 2 })
    XCTAssertEqual(
      rows(ScmLayout.build(changes, filter: "A1")),
      [
        .allChanges(count: 3),
        .header(.staged, count: 0, bulk: bulk), .note(.staged, .empty),
        .header(.changes, count: 3, bulk: bulk), file("src/a10.swift"),
      ], "総件数は絞り込みに依らない")
    XCTAssertEqual(
      rows(ScmLayout.build(changes, filter: "zzz")),
      [
        .allChanges(count: 3),
        .header(.staged, count: 0, bulk: bulk), .note(.staged, .empty),
        .header(.changes, count: 3, bulk: bulk), .note(.changes, .noMatches),
      ])
    let emptyLayout = ScmLayout.build(.empty, filter: "")
    XCTAssertEqual(emptyLayout.items.first, .allChanges(count: 0), "件数 0 でも「すべての変更」行を出す")
    XCTAssertEqual(emptyLayout.index[.allChanges], 0)
  }

  func testScmBranchExtractsNameOrDetachedSha() {
    let named = ScmBranch(status.branch)
    XCTAssertEqual(named?.label, "main")
    let detached = ScmBranch(
      GitStatus.Branch(name: nil, commit: "1234567890abcdef", upstream: nil))
    XCTAssertEqual(detached?.label, "1234567")
    XCTAssertNil(ScmBranch(GitStatus.Branch(name: nil, commit: nil, upstream: nil)))
    XCTAssertNil(ScmBranch(nil))
  }
}

extension ScmRowsTests {
  @MainActor
  func testScmRowBandAvoidsScrollbarAndDrawsSafelyAtNarrowWidths() throws {
    let changes = ScmChanges.build(status)
    let layout = ScmLayout.build(changes, filter: "")
    let view = ScmRowView(frame: NSRect(x: 0, y: 0, width: 200, height: 30))
    let headerRow = try XCTUnwrap(layout.index[.section(.changes)])
    view.show(layout.items[headerRow], language: .en, emoji: nil)
    XCTAssertEqual(view.band.minX, Theme.Layout.editorScmListInset)
    XCTAssertEqual(view.band.maxX, 200 - Theme.Layout.editorScmListInset)
    let rightmostButton = try XCTUnwrap(view.buttonRects().map(\.1.maxX).max())
    XCTAssertLessThanOrEqual(
      rightmostButton, 200 - Theme.Layout.editorSidebarScrollbar,
      "見出しの一括ボタンが右端のスクロールバーと重ならない")

    for width: CGFloat in [0, 1, 6, 12, 13, 18, 23, 24] {
      view.frame = NSRect(x: 0, y: 0, width: width, height: 22)
      view.isSelected = true
      view.pointer = NSPoint(x: width / 2, y: 11)
      let bitmap = try XCTUnwrap(
        NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: max(1, Int(width)), pixelsHigh: 22,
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
