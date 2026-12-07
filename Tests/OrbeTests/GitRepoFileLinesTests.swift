import OrbeTestSupport
import XCTest

@testable import Orbe

/// 1 つのファイルの差分の、追加と削除の行数（`GitRepo.lineCounts(of:in:)`）。実 git の一時リポジトリで数える。
///
/// 壊れると何が起きるか: 差分の見出しの `+6 −2` が git の数と食い違う——改行で終わる最後の行の後を 1 行に数える（未追跡の
/// ファイルが毎回 1 多い）、未追跡のファイルに数が出ない、rename して直したファイルを全行の追加に数える、ステージ済みの
/// 差分に作業ツリーだけの変更まで数える。
@MainActor
final class GitRepoFileLinesTests: OrbeTestCase {
  private func counts(_ temp: TempGitRepo, _ path: String, _ diff: GitFileDiff) -> GitLineCounts? {
    var opened: GitRepo?
    GitRepo.open(cwd: temp.root) { opened = $0 }
    pumpMain(until: { opened != nil }, "開く")
    var result: GitLineCounts??
    opened?.lineCounts(of: path, in: diff) { result = .some($0) }
    pumpMain(until: { result != nil }, "行数が読める")
    return result ?? nil
  }

  /// 作業ツリーの差分は index と比べ、未追跡のファイルは全行を追加に数える。どちらも改行で終わる最後の行の後は数えない。
  /// 差分の無いファイルとバイナリのファイルは 0 行。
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

  /// 観測は index を書き換えない。stat だけ変わったファイル（同じ内容で mtime が違う）の作業ツリーの差分を数えても、
  /// キャッシュの更新で index を書き直さないので、利用者の git が index.lock で落ちない。
  func testCountingTheWorkingTreeDoesNotRewriteTheIndex() throws {
    let temp = try TempGitRepo()
    let index = temp.root + "/.git/index"
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -100)], ofItemAtPath: temp.root + "/a.txt")
    let before = try Data(contentsOf: URL(fileURLWithPath: index))

    XCTAssertEqual(counts(temp, "a.txt", .workingTree), GitLineCounts(added: 0, deleted: 0))
    XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: index)), before)
  }

  /// ステージ済みの差分は HEAD と index の差だけを数え、rename したファイルは元のパスの版と比べる。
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

  /// HEAD ↔ 作業ツリーの象限 1・2（`AD`・`U`/`A`/`AM`/`git add -N`・新規バイナリ）が実 git の行数と一致する。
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

  /// HEAD ↔ 作業ツリーの象限 3・4（`D`/`MD`/`RD`・`MM`・打ち消し・重編集 `RM`・`DU`）が実 git の行数と一致する。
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

  /// HEAD ↔ 作業ツリーの計測は index を書き換えず、変更なし既存ファイル・初回コミット前・ハイフン始まりパスでも正確に数える。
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

    // 初回コミット前（HEAD 不在）のリポジトリでも A. / AM / AD / ? が実 git と一致する。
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

  /// サブモジュールの通常ファイル置換（`DU`・テキスト/バイナリ）や rename（無変更・コミット移動）で、
  /// HEAD ↔ 作業ツリーの行数計測が実 git と一致する。
  func testHeadToWorkingTreeCountsSubmoduleDUAndRenameAccurately() throws {
    let temp = try TempGitRepo()
    func addSubmodule(_ name: String) throws {
      try temp.write("\(name)/f.txt", "f\n")
      for args in [
        ["-C", name, "init", "-q", "-b", "main"], ["-C", name, "add", "f.txt"],
        ["-C", name, "-c", "user.email=t@e", "-c", "user.name=t", "commit", "-qm", "init"],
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

    // サブモジュールを index から外して通常ファイルへ置換（DU: テキスト 2 行 → +2 -1、バイナリ → 0/0）
    XCTAssertTrue(temp.git(["rm", "--cached", "-q", "sub_du"]).isSuccess)
    try FileManager.default.removeItem(at: temp.url("sub_du"))
    try temp.write("sub_du", "line1\nline2\n")
    XCTAssertTrue(temp.git(["rm", "--cached", "-q", "sub_du_bin"]).isSuccess)
    try FileManager.default.removeItem(at: temp.url("sub_du_bin"))
    try Data([0x00, 0x01, 0x02, 0x00]).write(to: temp.url("sub_du_bin"))

    // サブモジュールの無変更 rename（0/0）とコミット移動付き rename（+1 -1）
    XCTAssertTrue(temp.git(["mv", "sub_old", "sub_new"]).isSuccess)
    XCTAssertTrue(temp.git(["mv", "sub_move_old", "sub_move_new"]).isSuccess)
    try temp.write("sub_move_new/f.txt", "f2\n")
    for args in [
      ["-C", "sub_move_new", "add", "f.txt"],
      ["-C", "sub_move_new", "-c", "user.email=t@e", "-c", "user.name=t", "commit", "-qm", "next"],
    ] {
      XCTAssertTrue(temp.git(args).isSuccess, "\(args)")
    }

    // サブモジュール rename 跡地ディレクトリ配下に別ファイルがあっても合算されない。
    try FileManager.default.createDirectory(
      at: temp.url("sub_old"), withIntermediateDirectories: true)
    try temp.write("sub_old/Wrapper.swift", "1\n2\n3\n4\n5\n")
    XCTAssertTrue(temp.git(["add", "sub_old/Wrapper.swift"]).isSuccess)

    let duCount = counts(
      temp, "sub_du",
      .headToWorkingTree(head: .submodule, workingTree: .file, removedFromIndex: true))
    let duBinCount = counts(
      temp, "sub_du_bin",
      .headToWorkingTree(head: .submodule, workingTree: .file, removedFromIndex: true))
    let renamedCount = counts(
      temp, "sub_new",
      .headToWorkingTree(head: .submodule, workingTree: .submodule, originalPath: "sub_old"))
    let movedCount = counts(
      temp, "sub_move_new",
      .headToWorkingTree(head: .submodule, workingTree: .submodule, originalPath: "sub_move_old"))
    XCTAssertEqual(duCount, GitLineCounts(added: 2, deleted: 1), "サブモジュール DU は +2 -1")
    XCTAssertEqual(duBinCount, GitLineCounts(added: 0, deleted: 0), "バイナリ置換のサブモジュール DU は 0/0")
    XCTAssertEqual(renamedCount, GitLineCounts(added: 0, deleted: 0), "無変更 rename は跡地配下を合算しない")
    XCTAssertEqual(movedCount, GitLineCounts(added: 1, deleted: 1), "コミット移動付き rename は +1 -1")
  }

  /// リビジョン範囲風パス（`..HEAD`）の `RM`/`DU`、ファイル名 `"-"`、ディレクトリ/FIFO 向け symlink、
  /// 空ファイル・不在/ディレクトリの `--no-index`、`.gitignore` 対象の `git rm --cached` を安全かつ正確に数える。
  func testLineCountsHandlesSpecialPathsSymlinksAndIgnoredCachedRemoval() throws {
    let temp = try TempGitRepo()
    try temp.write("..HEAD", "h1\nh2\n")
    try temp.write("ign.txt", "i1\ni2\ni3\n")
    try temp.write(".gitignore", "ign.txt\n")
    XCTAssertTrue(temp.git(["add", "-f", "--", "..HEAD", "ign.txt", ".gitignore"]).isSuccess)
    XCTAssertTrue(temp.git(["commit", "-qm", "special"]).isSuccess)

    // RM で元パスが "..HEAD" でもリビジョン範囲インジェクションを起こさず blob OID で比べる。
    XCTAssertTrue(temp.git(["mv", "--", "..HEAD", "renamed.txt"]).isSuccess)
    try temp.write("renamed.txt", "h1\nH2\nh3\n")
    // ファイル名 "-" が標準入力扱いにならず実ファイルの行数を返す。
    try temp.write("-", "d1\nd2\n")
    // 0 バイト空ファイルは 0/0、不在・ディレクトリは nil。
    try temp.write("empty.txt", "")
    try FileManager.default.createDirectory(at: temp.url("adir"), withIntermediateDirectories: true)
    // ディレクトリ・FIFO 向け symlink はリンク先を辿らず readlink 文字列から 1 行を返す。
    try FileManager.default.createSymbolicLink(
      atPath: temp.root + "/sym_dir", withDestinationPath: "/tmp")
    XCTAssertEqual(mkfifo(temp.root + "/pipe", 0o600), 0)
    try FileManager.default.createSymbolicLink(
      atPath: temp.root + "/sym_fifo", withDestinationPath: "pipe")
    // .gitignore 対象の git rm --cached は作業ツリーに実ファイルが残っていても全行削除を返す。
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
