import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class GitRepoFileLinesTests: OrbeTestCase {
  private func counts(_ temp: TempGitRepo, _ path: String, _ diff: GitFileDiff) -> GitLineCounts? {
    var opened: GitRepo?
    GitRepo.open(cwd: temp.root) { opened = $0.repo }
    pumpMain(until: { opened != nil }, "開く")
    var result: GitLineCounts??
    opened?.lineCounts(of: path, in: diff) { result = .some($0) }
    pumpMain(until: { result != nil }, "行数が読める")
    return result ?? nil
  }

  func testTheWorkingTreeAndAnUntrackedFileCountAsGitDoes() throws {
    let temp = try TempGitRepo()
    try temp.write("a.txt", "one\ntwo\n")
    XCTAssertTrue(temp.git(["add", "a.txt"]).isSuccess)
    try temp.write("a.txt", "one\nTWO\nthree\n")
    try temp.write("new.txt", "x\ny\n")
    try Data([0, 1, 2, 0]).write(to: temp.dir.appendingPathComponent("bin.dat"))
    try temp.write("same.txt", "s\n")
    XCTAssertTrue(temp.git(["add", "same.txt"]).isSuccess)

    XCTAssertEqual(counts(temp, "a.txt", .workingTree), GitLineCounts(added: 2, deleted: 1))
    XCTAssertEqual(counts(temp, "new.txt", .untracked), GitLineCounts(added: 2, deleted: 0))
    XCTAssertEqual(counts(temp, "bin.dat", .untracked), GitLineCounts(added: 0, deleted: 0))
    XCTAssertEqual(counts(temp, "same.txt", .workingTree), GitLineCounts(added: 0, deleted: 0))
  }

  func testCountingTheWorkingTreeDoesNotRewriteTheIndex() throws {
    let temp = try TempGitRepo()
    let index = temp.root + "/.git/index"
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -100)], ofItemAtPath: temp.root + "/a.txt")
    let before = try Data(contentsOf: URL(fileURLWithPath: index))

    XCTAssertEqual(counts(temp, "a.txt", .workingTree), GitLineCounts(added: 0, deleted: 0))
    XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: index)), before)
  }

  func testAStagedRenameCountsAgainstTheOriginalPath() throws {
    let temp = try TempGitRepo()
    try temp.write("old.txt", "1\n2\n3\n4\n")
    XCTAssertTrue(temp.git(["add", "old.txt"]).isSuccess)
    XCTAssertTrue(temp.git(["commit", "-qm", "old"]).isSuccess)
    XCTAssertTrue(temp.git(["mv", "old.txt", "new.txt"]).isSuccess)
    try temp.write("new.txt", "1\n2\n3\n4\n5\n")
    XCTAssertTrue(temp.git(["add", "new.txt"]).isSuccess)
    try temp.write("new.txt", "1\n2\n3\n4\n5\nunstaged\n")

    XCTAssertEqual(
      counts(temp, "new.txt", .staged(originalPath: "old.txt")),
      GitLineCounts(added: 1, deleted: 0))
  }

  func testHeadToWorkingTreeCountsNewAndAbsentFilesAccurately() throws {
    let temp = try TempGitRepo()
    try temp.write("ad.txt", "ad1\nad2\n")
    XCTAssertTrue(temp.git(["add", "ad.txt"]).isSuccess)
    try FileManager.default.removeItem(at: temp.url("ad.txt"))
    try temp.write("u.txt", "u1\nu2\nu3\n")
    try temp.write("added.txt", "a1\n")
    XCTAssertTrue(temp.git(["add", "added.txt"]).isSuccess)
    try temp.write("am.txt", "am1\n")
    XCTAssertTrue(temp.git(["add", "am.txt"]).isSuccess)
    try temp.write("am.txt", "am1\nam2\nam3\n")
    try temp.write("intent.txt", "i1\ni2\n")
    XCTAssertTrue(temp.git(["add", "-N", "intent.txt"]).isSuccess)
    try Data([0, 1, 2, 0]).write(to: temp.url("new.bin"))
    XCTAssertTrue(temp.git(["add", "new.bin"]).isSuccess)

    assertAllChangesCounts(
      in: temp,
      expected: [
        "ad.txt": GitLineCounts(added: 0, deleted: 0),
        "u.txt": GitLineCounts(added: 3, deleted: 0),
        "added.txt": GitLineCounts(added: 1, deleted: 0),
        "am.txt": GitLineCounts(added: 3, deleted: 0),
        "intent.txt": GitLineCounts(added: 2, deleted: 0),
        "new.bin": GitLineCounts(added: 0, deleted: 0),
      ])
  }

  func testHeadToWorkingTreeCountsTrackedDeletionsEditsRenamesAndDUAccurately() throws {
    let temp = try TempGitRepo()
    try temp.write("m.txt", "1\n2\n3\n")
    try temp.write("cancel.txt", "a\nb\n")
    try temp.write("d.txt", "d1\nd2\n")
    try temp.write("md.txt", "m1\nm2\nm3\n")
    try temp.write("rd_old.txt", "r1\nr2\nr3\nr4\n")
    try temp.write("rm_old.txt", "o1\no2\no3\no4\no5\n")
    try temp.write("du.txt", "u1\nu2\n")
    try temp.write("du_same.txt", "s1\ns2\n")
    XCTAssertTrue(temp.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(temp.git(["commit", "-qm", "base"]).isSuccess)

    XCTAssertTrue(temp.git(["rm", "-q", "d.txt"]).isSuccess)
    try temp.write("md.txt", "m1\nM2\nm3\n")
    XCTAssertTrue(temp.git(["add", "md.txt"]).isSuccess)
    try FileManager.default.removeItem(at: temp.url("md.txt"))
    XCTAssertTrue(temp.git(["mv", "rd_old.txt", "rd_new.txt"]).isSuccess)
    try FileManager.default.removeItem(at: temp.url("rd_new.txt"))
    try temp.write("rd_old.txt", "other\n")
    try temp.write("m.txt", "1\nTWO\n3\n")
    XCTAssertTrue(temp.git(["add", "m.txt"]).isSuccess)
    try temp.write("m.txt", "1\nTWO\nTHREE\n4\n")
    try temp.write("cancel.txt", "a\nB\n")
    XCTAssertTrue(temp.git(["add", "cancel.txt"]).isSuccess)
    try temp.write("cancel.txt", "a\nb\n")
    XCTAssertTrue(temp.git(["mv", "rm_old.txt", "rm_new.txt"]).isSuccess)
    try temp.write("rm_new.txt", "alpha\nbeta\ngamma\ndelta\nepsilon\nzeta\n")
    XCTAssertTrue(temp.git(["rm", "-q", "du.txt"]).isSuccess)
    try temp.write("du.txt", "u1\nU2\nu3\n")
    XCTAssertTrue(temp.git(["rm", "-q", "du_same.txt"]).isSuccess)
    try temp.write("du_same.txt", "s1\ns2\n")

    assertAllChangesCounts(
      in: temp,
      expected: [
        "d.txt": GitLineCounts(added: 0, deleted: 2),
        "md.txt": GitLineCounts(added: 0, deleted: 3),
        "rd_new.txt": GitLineCounts(added: 0, deleted: 4),
        "m.txt": GitLineCounts(added: 3, deleted: 2),
        "cancel.txt": GitLineCounts(added: 0, deleted: 0),
        "rm_new.txt": GitLineCounts(added: 6, deleted: 5),
        "du.txt": GitLineCounts(added: 2, deleted: 1),
        "du_same.txt": GitLineCounts(added: 0, deleted: 0),
      ])
  }

  func testHeadToWorkingTreeKeepsIndexUnchangedAndHandlesInitialCommitAndDashPaths() throws {
    let temp = try TempGitRepo()
    try temp.write("-orig.txt", "a\nb\n")
    try temp.write("-du.txt", "x\ny\n")
    XCTAssertTrue(temp.git(["add", "--", "-orig.txt", "-du.txt"]).isSuccess)
    XCTAssertTrue(temp.git(["commit", "-qm", "dash"]).isSuccess)

    let indexPath = temp.root + "/.git/index"
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -100)], ofItemAtPath: temp.root + "/a.txt")
    let beforeIndex = try Data(contentsOf: URL(fileURLWithPath: indexPath))
    XCTAssertEqual(
      counts(temp, "a.txt", .headToWorkingTree(head: .file, workingTree: .file)),
      GitLineCounts(added: 0, deleted: 0))
    XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: indexPath)), beforeIndex)

    XCTAssertTrue(temp.git(["mv", "--", "-orig.txt", "-ren.txt"]).isSuccess)
    try temp.write("-ren.txt", "a\nB\nc\n")
    XCTAssertTrue(temp.git(["rm", "-q", "--", "-du.txt"]).isSuccess)
    try temp.write("-du.txt", "x\ny\nz\n")
    try temp.write("-new.txt", "n1\nn2\n")
    assertAllChangesCounts(
      in: temp,
      expected: [
        "a.txt": GitLineCounts(added: 0, deleted: 0),
        "-ren.txt": GitLineCounts(added: 2, deleted: 1),
        "-du.txt": GitLineCounts(added: 1, deleted: 0),
        "-new.txt": GitLineCounts(added: 2, deleted: 0),
      ])

    let initial = try TempGitRepo(initialCommit: false)
    try initial.write("added.txt", "1\n2\n")
    XCTAssertTrue(initial.git(["add", "added.txt"]).isSuccess)
    try initial.write("am.txt", "1\n")
    XCTAssertTrue(initial.git(["add", "am.txt"]).isSuccess)
    try initial.write("am.txt", "1\n2\n3\n")
    try initial.write("ad.txt", "gone\n")
    XCTAssertTrue(initial.git(["add", "ad.txt"]).isSuccess)
    try FileManager.default.removeItem(at: initial.url("ad.txt"))
    try initial.write("u.txt", "u\n")
    assertAllChangesCounts(
      in: initial,
      expected: [
        "added.txt": GitLineCounts(added: 2, deleted: 0),
        "am.txt": GitLineCounts(added: 3, deleted: 0),
        "ad.txt": GitLineCounts(added: 0, deleted: 0),
        "u.txt": GitLineCounts(added: 1, deleted: 0),
      ])
  }

  func testHeadToWorkingTreeCountsSubmoduleDUAndRenameAccurately() throws {
    let temp = try TempGitRepo()
    func addSubmodule(_ name: String) throws {
      try temp.write("\(name)/f.txt", "\(name)\n")
      for args in [
        ["-C", name, "init", "-q", "-b", "main"], ["-C", name, "add", "f.txt"],
        ["-C", name, "-c", "user.email=t@e", "-c", "user.name=t", "commit", "-qm", "init \(name)"],
      ] {
        XCTAssertTrue(temp.git(args).isSuccess, "\(args)")
      }
      XCTAssertTrue(temp.git(["add", name]).isSuccess)
    }
    try addSubmodule("sub_du")
    try addSubmodule("sub_du_bin")
    try addSubmodule("sub_old")
    try addSubmodule("sub_move_old")
    XCTAssertTrue(temp.git(["commit", "-qm", "subs"]).isSuccess)

    try addSubmodule("sub_added")

    XCTAssertTrue(temp.git(["rm", "--cached", "-q", "sub_du"]).isSuccess)
    try FileManager.default.removeItem(at: temp.url("sub_du"))
    try temp.write("sub_du", "line1\nline2\n")
    XCTAssertTrue(temp.git(["rm", "--cached", "-q", "sub_du_bin"]).isSuccess)
    try FileManager.default.removeItem(at: temp.url("sub_du_bin"))
    try Data([0x00, 0x01, 0x02, 0x00]).write(to: temp.url("sub_du_bin"))

    XCTAssertTrue(temp.git(["mv", "sub_old", "sub_new"]).isSuccess)
    XCTAssertTrue(temp.git(["mv", "sub_move_old", "sub_move_new"]).isSuccess)
    try temp.write("sub_move_new/f.txt", "f2\n")
    for args in [
      ["-C", "sub_move_new", "add", "f.txt"],
      ["-C", "sub_move_new", "-c", "user.email=t@e", "-c", "user.name=t", "commit", "-qm", "next"],
    ] {
      XCTAssertTrue(temp.git(args).isSuccess, "\(args)")
    }

    try FileManager.default.createDirectory(
      at: temp.url("sub_old"), withIntermediateDirectories: true)
    try temp.write("sub_old/Wrapper.swift", "1\n2\n3\n4\n5\n")
    XCTAssertTrue(temp.git(["add", "sub_old/Wrapper.swift"]).isSuccess)

    assertAllChangesCounts(
      in: temp,
      expected: [
        "sub_du": GitLineCounts(added: 2, deleted: 1),
        "sub_du_bin": GitLineCounts(added: 0, deleted: 0),
        "sub_new": GitLineCounts(added: 0, deleted: 0),
        "sub_move_new": GitLineCounts(added: 1, deleted: 1),
        "sub_added": GitLineCounts(added: 1, deleted: 0),
      ])
  }

  func testLineCountsHandlesSpecialPathsSymlinksAndIgnoredCachedRemoval() throws {
    let temp = try TempGitRepo()
    try temp.write("..HEAD", "h1\nh2\n")
    try temp.write("ign.txt", "i1\ni2\ni3\n")
    try temp.write(".gitignore", "ign.txt\n")
    XCTAssertTrue(temp.git(["add", "-f", "--", "..HEAD", "ign.txt", ".gitignore"]).isSuccess)
    XCTAssertTrue(temp.git(["commit", "-qm", "special"]).isSuccess)

    XCTAssertTrue(temp.git(["mv", "--", "..HEAD", "renamed.txt"]).isSuccess)
    try temp.write("renamed.txt", "h1\nH2\nh3\n")
    try temp.write("-", "d1\nd2\n")
    try temp.write("empty.txt", "")
    try FileManager.default.createDirectory(at: temp.url("adir"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: temp.root + "/sym_dir", withDestinationPath: "/tmp")
    XCTAssertEqual(mkfifo(temp.root + "/pipe", 0o600), 0)
    try FileManager.default.createSymbolicLink(
      atPath: temp.root + "/sym_fifo", withDestinationPath: "pipe")
    XCTAssertTrue(temp.git(["rm", "--cached", "-q", "ign.txt"]).isSuccess)

    assertAllChangesCounts(
      in: temp,
      expected: [
        "renamed.txt": GitLineCounts(added: 2, deleted: 1),
        "-": GitLineCounts(added: 2, deleted: 0),
        "empty.txt": GitLineCounts(added: 0, deleted: 0),
        "sym_dir": GitLineCounts(added: 1, deleted: 0),
        "sym_fifo": GitLineCounts(added: 1, deleted: 0),
        "ign.txt": GitLineCounts(added: 0, deleted: 3),
      ])
    XCTAssertNil(counts(temp, "missing.txt", .untracked), "不在ファイルは nil")
    XCTAssertNil(counts(temp, "adir", .untracked), "ディレクトリは nil")
    XCTAssertNil(counts(temp, "pipe", .untracked), "FIFO は nil")
  }

  private func assertAllChangesCounts(in temp: TempGitRepo, expected: [String: GitLineCounts]) {
    final class Observer: RootFilesObserver {
      func rootFiles(_ files: RootFiles, filesDidChange change: RootFiles.Change) {}
      func rootFilesStatusDidChange(_ files: RootFiles) {}
      func rootFiles(_ files: RootFiles, versionDidChange version: RootFiles.Version) {}
    }
    let observer = Observer()
    let diffs = expected.keys.map { RootFiles.CountedDiff(path: $0, kind: .allChanges) }
    let files = RootFiles(root: temp.root)
    files.addObserver(observer, counted: Set(diffs))
    pumpMain(until: { diffs.allSatisfy { files.lineCounts[$0] != nil } }, "HEAD ↔ 作業ツリーの行数が揃う")
    for (path, want) in expected {
      XCTAssertEqual(
        files.lineCounts[RootFiles.CountedDiff(path: path, kind: .allChanges)], want, path)
    }
    files.removeObserver(observer)
  }
}
