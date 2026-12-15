import XCTest

@testable import Orbe

/// status → 2 区分の行と、変更の列・グラフの列の行の組。
///
/// 壊れると何が起きるか。ステージした後に編集したファイルが片方の区分にしか出ない・競合がステージ済みに並んで一括で
/// 解決済みにされる・`git rm --cached` のファイルを解除できない・削除したファイルを「ファイルを開く」で開こうとする・
/// 未追跡を確認なしで捨てる側に数える・git が何も変えない行を一括操作に数える・ボタンの姿が古い行のまま残る・パスの順に
/// 並ばない・Changes の件数が変更のあるファイルの数と食い違う（両方の区分に出るファイルを 2 つに数える）・空の区分の見出しが
/// 消えて一括操作の場所が動く・絞り込みで一致の無い区分が何も言わずに空になる・注記の行に選択が止まる。グラフの列の頭にブランチが出ない・さらに表示が出ない・管理外でも空の枠が出る。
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

  /// 合わせた列 `all` は 2 区分をパス順に 1 件ずつへまとめ、状態の字を競合・作業ツリー存否・`existsInHead` から決める。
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

  /// 一覧の集合ハッシュは、ステージ・解除でファイル集合が変わらない間は「すべての変更」で同じ値を保つ。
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

  /// 「ファイルを開く」が押せるのは、作業ツリーにファイルとして在る行だけ——作業ツリーに無い競合（`DD`・競合中に消した
  /// `UU`）・rename の後に消したファイルとサブモジュールの行（ステージ済みも変更も）は開けない。シンボリックリンク・ファイルに
  /// 置き換えたサブモジュール・index から外して作業ツリーに残したファイル（`?` 行が出る場合）は開ける。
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

  /// 破棄でゴミ箱へ移る行は、作業ツリー側が未追跡か intent-to-add（作業ツリー側の追加・rename）の行。確認が要るのは戻す
  /// パスを含む破棄——ゴミ箱へ移らない行か、元パスを持つ行（intent-to-add の rename の元パスは戻す）。確認の文はゴミ箱へ移る
  /// 行を数える。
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

  /// すべてステージ・ステージ済みが無いときのコミットに入る行は「変更」の行から、競合と中身だけ変わったサブモジュールを
  /// 除いたもの。すべて破棄に入る行は、競合とサブモジュールのままの変化（コミットが動いたものも）を除いたもの。どれも行と
  /// しては出る。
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

  /// 同じ行の枠に、ボタンの押せる・押せないだけが違う行を描き直させると、ボタンの姿が入れ替わる（パス・印は同じなので、
  /// 中身の同一性にボタンの可否が入っていないと前の姿のまま残る）。
  @MainActor
  func testARowRedrawnWithOnlyItsButtonsChangedShowsTheNewButtons() {
    let view = ScmRowView(frame: .zero)
    func enabled(_ submodule: GitStatus.SubmoduleChange?) -> [Bool] {
      let file = ScmChanges.File(
        row: GitStatus.Row(path: "sub", originalPath: nil), badge: .modified,
        opensAsFile: true, discardMovesToTrash: false, submodule: submodule)
      view.show(.file(.changes, file), language: .en, emoji: nil)
      guard case .file(let content) = view.content else { return [] }
      return content.buttons.map(\.isEnabled)
    }
    XCTAssertEqual(enabled(.content), [false, false], "破棄・ステージ")
    XCTAssertEqual(enabled(.commit(dirty: false)), [false, true])
    XCTAssertEqual(enabled(nil), [true, true])
    XCTAssertEqual(enabled(.content), [false, false])
  }

  /// 「変更」の見出しのすべてステージ・すべて破棄は、入る行が無ければ押せない姿になる（競合とサブモジュールの行しか無い
  /// とき、押せる姿のままだと何も起きない）。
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

  /// 変更の列はいつも 2 区分の見出しを出し、ファイルの行が無い区分には注記の行を置く（絞り込む前は「なし」、絞り込んで一致が
  /// 無ければ「一致するファイルがありません。」）。絞り込みは、大文字小文字を区別せず、パスに絞り込みの文字列を含むファイルを
  /// 残す。注記の行は選べない。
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

  /// グラフの列は頭にブランチの行、コミット（縦の線の端は最初と最後）、続きがあれば「さらに表示」。ブランチが無ければ空。
  func testTheGraphRowsStartWithTheBranchAndEndWithMoreOnlyWhenThereIsMore() throws {
    let branch = ScmBranch(status.branch)
    func commit(_ oid: String) -> GitGraphCommit {
      GitGraphCommit(
        oid: oid, subject: oid, author: "", authoredAt: nil, isMerge: false, localBranches: [],
        remoteBranches: [], isPushed: false)
    }
    let commits = [commit("c2"), commit("c1")]
    let layout = ScmGraphLayout.build(
      branch: branch, graph: GitCommitGraph(commits: commits, hasMore: true))
    XCTAssertEqual(
      layout.items,
      [
        .branch(try XCTUnwrap(branch)),
        .commit(commits[0], isFirst: true, isLast: false),
        .commit(commits[1], isFirst: false, isLast: true), .more,
      ])
    XCTAssertEqual(
      ScmGraphLayout.build(branch: branch, graph: nil).items, [.branch(try XCTUnwrap(branch))],
      "読む前もブランチの行は出る")
    XCTAssertEqual(
      ScmGraphLayout.build(branch: nil, graph: GitCommitGraph(commits: commits, hasMore: false)),
      .empty)
  }
}

extension ScmRowsTests {
  /// `ScmRowView` の帯は左右に 6pt の余白を取り、見出しの一括操作ボタンは右端のスクロールバー（幅 10）と重ならない。
  /// 狭い幅（0〜24pt）で選択・ホバーを描画しても角丸クランプで落ちない。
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
