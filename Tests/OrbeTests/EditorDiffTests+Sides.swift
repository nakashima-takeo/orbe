import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  func testADiffOnlyDocumentThatComesBackShowsNothingUntilItsRowsArrive() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let (tab, _) = tab()
    let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    waitRows(diff, "変更が出る") { !$0.isEmpty }
    let contents = try Data(contentsOf: repo.url("a.txt"))
    try FileManager.default.removeItem(at: repo.url("a.txt"))
    pumpMain(until: { diff.document == nil && diff.content == .ready }, "消えたファイルの diff")

    try contents.write(to: repo.url("a.txt"))
    try XCTUnwrap(diff.rootObserver).rootFiles(diff.files, filesDidChange: .scanAll)
    XCTAssertNotNil(diff.document, "前提: 戻ったファイルの文書に替わる")
    XCTAssertEqual(diff.content, .loading, "並びが載るまで何も出さない")
    XCTAssertNil(diff.newSurface)
    waitRows(diff, "行差分が届く") { self.removedLines($0) == [1] }
  }

  func testADiffSwitchesToTheUnsavedDocumentWhenItsFileComesBack() throws {
    try repo.write("b.txt", "b\n")
    let (tab, _) = tab()
    let document = try tab.group.editor.open(repo.url("a.txt"), as: .pinned)
    document.surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: "Z")
    let contents = try Data(contentsOf: repo.url("a.txt"))
    try FileManager.default.removeItem(at: repo.url("a.txt"))
    let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    XCTAssertNil(diff.document, "前提: 消えたファイルの diff")

    try contents.write(to: repo.url("a.txt"))
    pumpMain(until: { diff.document === document }, "戻ったファイルの未保存の文書を使う")
    XCTAssertEqual(tab.group.editor.documents.map(\.isDirty), [true], "未保存のまま")
  }

  func testAnUntrackedFilesDiffCatchesUpWhenTheUnsavedMarkClearsLater() throws {
    try repo.write("b.txt", "b\n")
    try repo.write("u.txt", "u\n")
    let (tab, _) = tab()
    let document = try tab.group.editor.open(repo.url("u.txt"), as: .pinned)
    document.surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: "Z")
    let diff = try tab.group.editor.openDiff(id("u.txt", .workingTree))
    waitRows(diff, "追加が出る") { $0.style(ofLine: 0) == DiffStyle.added }
    try FileManager.default.removeItem(at: repo.url("u.txt"))
    pumpMain(until: { diff.workingTree?.workingStale == true }, "前提: 消えたと知り、読み直しを保留した")
    XCTAssertTrue(diff.document === document, "前提: 未保存の間は手放さない")

    document.surface.replaceAll(with: "u\n")
    XCTAssertTrue(document.isDirty, "前提: 同じ長さなので、未保存は裏の比べで後から下りる")
    pumpMain(until: { !document.isDirty }, "前提: 未保存が下りる")
    XCTAssertEqual(diff.content, .unavailable(.nowhere), "未保存が下りた時点で追いつく")
  }

  func testADiffOfAPathInNeitherSideSaysWhy() throws {
    try repo.write("b.txt", "b\n")
    let (tab, _) = tab()
    let pane = tab.group.view.editor
    let working = try tab.group.editor.openDiff(id("nope.txt", .workingTree))
    pumpMain(until: { working.content == .unavailable(.nowhere) }, "作業ツリー")
    pumpMain(until: { pane.diffNotice == .editorDiffNowhereInWorkingTree })
    let staged = try tab.group.editor.openDiff(id("nope.txt", .staged))
    pumpMain(until: { staged.content == .unavailable(.nowhere) }, "ステージ済み")
    pumpMain(until: { pane.diffNotice == .editorDiffNowhereStaged })

    try repo.write("u.txt", "u\n")
    let untracked = try tab.group.editor.openDiff(id("u.txt", .workingTree))
    waitRows(untracked, "追加が出る") { $0.style(ofLine: 0) == DiffStyle.added }
    try FileManager.default.removeItem(at: repo.url("u.txt"))
    pumpMain(until: { untracked.content == .unavailable(.nowhere) }, "開いた後で両側とも無くなった")
  }

  func testATrackedDirectoryReplacedByASymlinkShowsTheFileAsRemoved() throws {
    try repo.write("dir/f.txt", "f\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "dir"]).isSuccess)
    let outside = TestScratch.caseDir.appendingPathComponent("outside-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    try Data("other\n".utf8).write(to: outside.appendingPathComponent("f.txt"))
    try FileManager.default.removeItem(at: repo.url("dir"))
    try FileManager.default.createSymbolicLink(at: repo.url("dir"), withDestinationURL: outside)
    let (tab, _) = tab()
    let diff = try tab.group.editor.openDiff(id("dir/f.txt", .workingTree))
    waitRows(diff, "全部の行が削除") { self.removedLines($0) == [0, 1] }
    XCTAssertNil(diff.document, "リンク先の文書を開かない")
  }

  func testASubmoduleRowShowsTheSubprojectCommitLines() throws {
    try repo.addSubmodule("sub")
    let commit = {
      self.repo.git(["-C", "sub", "rev-parse", "HEAD"]).stdoutText.trimmingCharacters(in: .newlines)
    }
    let first = commit()
    try repo.write("sub/t.txt", "changed\n")
    let (tab, _) = tab()
    let dirty = try tab.group.editor.openDiff(id("sub", .workingTree))
    waitRows(dirty, "中身だけ変わった") { _ in
      self.text(dirty.newRevision) == "Subproject commit \(first)-dirty"
    }
    XCTAssertEqual(text(dirty.old), "Subproject commit \(first)")
    tab.group.editor.closeDiff(on: .changes)

    XCTAssertTrue(repo.git(["-C", "sub", "commit", "-qam", "inside"]).isSuccess)
    let second = commit()
    pumpMain(until: {
      dirty.files.status?.entries["sub"]?.unstagedSubmodule == .commit(dirty: false)
    })
    let moved = try tab.group.editor.openDiff(id("sub", .workingTree))
    pumpMain(until: { self.text(moved.newRevision) == "Subproject commit \(second)" }, "中でコミットした")
    XCTAssertEqual(text(moved.old), "Subproject commit \(first)")
    XCTAssertEqual(removedLines(try engine(moved.newSurface).rows), [0], "1 行の差")
    try repo.write("sub/t.txt", "changed again\n")
    pumpMain(
      until: { self.text(moved.newRevision) == "Subproject commit \(second)-dirty" },
      "コミットが動き、中も変わった")

    XCTAssertTrue(repo.git(["add", "sub"]).isSuccess)
    let staged = try tab.group.editor.openDiff(id("sub", .staged))
    pumpMain(until: { self.text(staged.newRevision) == "Subproject commit \(second)" }, "ステージ済み")
    XCTAssertEqual(text(staged.old), "Subproject commit \(first)")
  }

  func testASubmoduleDiffFollowsRepeatedCommitsInsideInBothGitDirLayouts() throws {
    let (tab, _) = tab()
    let files = RootFiles.shared(for: repo.root)
    let recorder = RootFilesTests.Recorder()
    files.addObserver(recorder)
    addTeardownBlock { @MainActor in files.removeObserver(recorder) }
    for (path, inTree) in [("sub", false), ("near", true)] {
      try repo.addSubmodule(path, gitDirInWorkingTree: inTree)
      let head = {
        self.repo.git(["-C", path, "rev-parse", "HEAD"]).stdoutText.trimmingCharacters(
          in: .newlines)
      }
      let diff = try tab.group.editor.openDiff(id(path, .workingTree))
      let first = head()
      pumpMain(until: { self.text(diff.newRevision) == "Subproject commit \(first)" }, path)
      XCTAssertTrue(
        recorder.settles(counting: \.watchNotifications), "\(path): サブモジュールを足したときの変化の知らせが出尽くす")

      for round in 1...2 {
        XCTAssertTrue(
          repo.git(["-C", path, "commit", "-q", "--allow-empty", "-m", "\(round)"]).isSuccess)
        let commit = head()
        pumpMain(
          until: { self.text(diff.newRevision) == "Subproject commit \(commit)" },
          "\(path): \(round) 回目")
      }
    }
  }

  func testASubmoduleReplacedByAFileIsAWholeReplacement() throws {
    try repo.addSubmodule("sub")
    let first = repo.git(["-C", "sub", "rev-parse", "HEAD"]).stdoutText.trimmingCharacters(
      in: .newlines)
    try FileManager.default.removeItem(at: repo.url("sub"))
    try repo.write("sub", "a file\nnow\n")
    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let diff = try tab.group.editor.openDiff(id("sub", .workingTree))
    waitRows(diff, "置き換え") { self.removedLines($0) == [0] }
    XCTAssertNotNil(diff.document, "新しい側はファイルの文書")
    XCTAssertEqual(text(diff.old), "Subproject commit \(first)")
    let rows = try engine(diff.newSurface).rows
    XCTAssertEqual(rows.style(ofLine: 0), DiffStyle.added)
    XCTAssertEqual(rows.style(ofLine: 2), DiffStyle.added, "全部の行が追加")
  }

  func testStagingAFileReplacedByASubmoduleKeepsBothSidesTogether() throws {
    try repo.write("sub", "x\ny\nz\n")
    XCTAssertTrue(repo.git(["add", "sub"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "sub file"]).isSuccess)
    try FileManager.default.removeItem(at: repo.url("sub"))
    try repo.write("sub/t.txt", "t\n")
    for args in [
      ["-C", "sub", "init", "-q", "-b", "main"], ["-C", "sub", "add", "t.txt"],
      ["-C", "sub", "-c", "user.email=t@e", "-c", "user.name=t", "commit", "-qm", "t"],
    ] {
      XCTAssertTrue(repo.git(args).isSuccess, "\(args)")
    }
    let inner = repo.git(["-C", "sub", "rev-parse", "HEAD"]).stdoutText.trimmingCharacters(
      in: .newlines)
    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let diff = try tab.group.editor.openDiff(id("sub", .workingTree))
    waitRows(diff, "ファイル → サブモジュールの置き換え") { _ in
      self.text(diff.newRevision) == "Subproject commit \(inner)"
    }
    XCTAssertEqual(text(diff.old), "x\ny\nz\n", "古い側は index のファイル")
    XCTAssertEqual(diff.revisionHunks, [LineHunk(old: 0..<4, new: 0..<1)], "丸ごとの置き換え")
    diff.dismiss()

    XCTAssertTrue(repo.git(["add", "sub"]).isSuccess)
    let index = RootFiles.Version(path: "sub", revision: .index)
    pumpMain(
      until: {
        if case .submodule? = diff.files.state(of: index) { return true }
        return false
      }, "index がサブモジュールになる")
    diff.present(.inline)
    pumpMain(
      until: { diff.revisionHunks.isEmpty && diff.oldSide.lines == 1 }, "中の HEAD が届くと 1 行どうし")

    let staged = try tab.group.editor.openDiff(id("sub", .staged))
    pumpMain(until: { staged.content == .ready && staged.newRevision != nil }, "ステージ済み")
    XCTAssertEqual(
      staged.revisionHunks, [LineHunk(old: 0..<4, new: 0..<1)], "ステージ済みも丸ごとの置き換え")
  }

  func testDeletingAFileAgainAfterItsIndexChangedShowsTheNewIndexAsRemoved() throws {
    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    try FileManager.default.removeItem(at: repo.url("a.txt"))
    let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    waitRows(diff, "全部の行が削除") { self.removedLines($0) == [0, 1, 2, 3, 4] }

    try repo.write("a.txt", "x\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    pumpMain(
      until: { diff.document != nil && diff.oldSource == .some("x\n") }, "前提: 戻した文書と新しい index")
    try FileManager.default.removeItem(at: repo.url("a.txt"))
    waitRows(diff, "新しい index の版の全部の行が削除") { _ in
      diff.document == nil && diff.oldSide.lines == 2
    }
    XCTAssertEqual(removedLines(try engine(diff.newSurface).rows), [0, 1])

    XCTAssertTrue(repo.git(["restore", "--staged", "a.txt"]).isSuccess)
    waitRows(diff, "元の index の版の全部の行が削除") { self.removedLines($0) == [0, 1, 2, 3, 4] }
  }

  func testReplacingARestoredFileWithARepositoryReplacesTheRowsWholeVisibleOrHidden() throws {
    for hidden in [false, true] {
      if hidden { try setUpWithError() }
      let (tab, _) = tab()
      detachBodyFromChanges(tab)
      try FileManager.default.removeItem(at: repo.url("a.txt"))
      let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
      waitRows(diff, "全部の行が削除") { self.removedLines($0) == [0, 1, 2, 3, 4] }
      try repo.write("a.txt", "x\n")
      XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
      pumpMain(
        until: { diff.document != nil && diff.oldSource == .some("x\n") && diff.content == .ready },
        "前提: 戻した文書と新しい index")
      if hidden { diff.dismiss() }

      let nested = repo.dir.path + "-nested-\(hidden)"
      for args in [
        ["init", "-q", "-b", "main", nested],
        [
          "-C", nested, "-c", "user.email=t@e", "-c", "user.name=t", "commit", "-q",
          "--allow-empty",
          "-m", "t",
        ],
      ] {
        XCTAssertTrue(repo.git(args).isSuccess, "\(args)")
      }
      try FileManager.default.removeItem(at: repo.url("a.txt"))
      try FileManager.default.moveItem(atPath: nested, toPath: repo.root + "/a.txt")
      if hidden {
        let working = try XCTUnwrap(diff.workingTree)
        pumpMain(until: { working.workingStale }, "前提: 隠している間に作業ツリーが変わったと知る")
        diff.present(.inline)
      } else {
        try XCTUnwrap(diff.rootObserver).rootFiles(diff.files, filesDidChange: .scanAll)
      }
      XCTAssertNil(diff.document, "前提: 文書が無くなった")
      XCTAssertTrue(diff.pending, "前提: 中の HEAD を読んでいる")
      XCTAssertEqual(diff.content, .loading, "中の HEAD を読む間は何も出さない")
      XCTAssertNil(diff.newSurface)

      waitRows(diff, hidden ? "見せ直した後の置き換え" : "見せたままの置き換え") { _ in
        diff.document == nil && diff.newRevisionSide.lines == 1
      }
      XCTAssertEqual(diff.revisionHunks, [LineHunk(old: 0..<2, new: 0..<1)], "丸ごとの置き換え")
    }
  }

  func testIntentToAddTreatsIndexAsAbsentInWorkingTreeAndStagedDiffs() throws {
    try repo.write("ita.txt", "\nsecond\n")
    XCTAssertTrue(repo.git(["add", "-N", "ita.txt"]).isSuccess)
    let (tab, _) = tab()
    let working = try tab.group.editor.openDiff(id("ita.txt", .workingTree))
    waitRows(working, "先頭空行も追加行として出る") {
      $0.style(ofLine: 0) == DiffStyle.added && $0.style(ofLine: 1) == DiffStyle.added
    }
    XCTAssertEqual(working.oldSource, .some(nil))
    XCTAssertNil(working.document?.baseline)

    let staged = try tab.group.editor.openDiff(id("ita.txt", .staged))
    pumpMain(until: { staged.content == .unavailable(.nowhere) }, "ステージ済み変更はまだ無い")
  }

  func text(_ revision: RevisionDocument?) -> String? {
    revision.map { String(decoding: $0.text.contiguousUnits(), as: UTF16.self) }
  }
}
