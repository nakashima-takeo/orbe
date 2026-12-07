import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 多重ハードリンク時の `SKILL.md` symlink 生バイト完全一致受理、別ディレクトリハードリンクへの
/// ケース違い fail-closed、`getattrlistat` 属性同時検証、および走査上限の `.skillTooManyEntries` を守る。
extension HarnessFileConfinementTests {
  /// 同一ディレクトリ内の 5 本ハードリンク通常ファイルおよび 3 本ハードリンク中間 symlink のすべてを、
  /// `readdir` 順に依らず生バイト完全一致で受理する。
  func testMultiHardlinkSkillTargetsAndIntermediateSymlinksSucceed() throws {
    let skills = TestScratch.caseDir.appendingPathComponent("multi-hl", isDirectory: true)
    let targetSkill = skills.appendingPathComponent("targets", isDirectory: true)
    try FileManager.default.createDirectory(at: targetSkill, withIntermediateDirectories: true)

    let targetNames = (0..<5).map { "h\($0).md" }
    let firstTarget = targetSkill.appendingPathComponent(targetNames[0])
    try Data("multi-body".utf8).write(to: firstTarget)
    for name in targetNames.dropFirst() {
      XCTAssertEqual(
        Darwin.link(firstTarget.path, targetSkill.appendingPathComponent(name).path), 0)
    }

    let skillMd = targetSkill.appendingPathComponent("SKILL.md")
    for name in targetNames {
      _ = try? FileManager.default.removeItem(at: skillMd)
      try link(at: skillMd, to: name)
      let result = try readSkill(in: skills, name: "targets")
      XCTAssertEqual(result.skillMarkdownData, Data("multi-body".utf8), name)
      XCTAssertEqual(result.digestSHA256.count, 64, name)
    }

    // 3 本ハードリンクされた中間 symlink すべてで受理されることを確認する。
    let midSkill = skills.appendingPathComponent("mid-links", isDirectory: true)
    try FileManager.default.createDirectory(at: midSkill, withIntermediateDirectories: true)
    try Data("via-mid-hl".utf8).write(to: midSkill.appendingPathComponent("real.md"))
    let midNames = ["m0", "m1", "m2"]
    let firstMid = midSkill.appendingPathComponent(midNames[0])
    try link(at: firstMid, to: "real.md")
    for name in midNames.dropFirst() {
      let dst = midSkill.appendingPathComponent(name)
      XCTAssertEqual(linkat(AT_FDCWD, firstMid.path, AT_FDCWD, dst.path, 0), 0)
    }
    var midStat = stat()
    XCTAssertEqual(lstat(firstMid.path, &midStat), 0)
    XCTAssertEqual(midStat.st_nlink, 3)

    let midSkillMd = midSkill.appendingPathComponent("SKILL.md")
    for name in midNames {
      _ = try? FileManager.default.removeItem(at: midSkillMd)
      try link(at: midSkillMd, to: name)
      let result = try readSkill(in: skills, name: "mid-links")
      XCTAssertEqual(result.skillMarkdownData, Data("via-mid-hl".utf8), name)
    }
  }

  /// 別ディレクトリにハードリンクがある単一リンク（`st_nlink == 2`）へのケース違い symlink、
  /// および `st_nlink == 1` の古い `stat` 取得後に多重ハードリンク化されたケース違い名を fail-closed で拒否する。
  func testCrossDirectoryAndRacedHardlinksRejectCaseMismatchFailClosed() throws {
    let skills = TestScratch.caseDir.appendingPathComponent("cross-hl", isDirectory: true)
    let skill = skills.appendingPathComponent("s", isDirectory: true)
    let sub = skill.appendingPathComponent("sub", isDirectory: true)
    let other = skill.appendingPathComponent("other", isDirectory: true)
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)

    let fileA = sub.appendingPathComponent("a.md")
    try Data("cross".utf8).write(to: fileA)
    guard FileManager.default.fileExists(atPath: sub.appendingPathComponent("A.md").path) else {
      throw XCTSkip("大文字小文字を区別するボリューム")
    }
    XCTAssertEqual(Darwin.link(fileA.path, other.appendingPathComponent("b.md").path), 0)

    let skillMd = skill.appendingPathComponent("SKILL.md")
    try link(at: skillMd, to: "sub/A.md")
    assertFailure(try readSkill(in: skills, name: "s"), .unreadable)

    try FileManager.default.removeItem(at: skillMd)
    try link(at: skillMd, to: "sub/a.md")
    XCTAssertEqual(try readSkill(in: skills, name: "s").skillMarkdownData, Data("cross".utf8))

    // st_nlink == 1 の古い stat 取得後にハードリンクが増えても、getattrlistat の linkCount 同時検証で拒否する。
    let raceDir = skills.appendingPathComponent("race", isDirectory: true)
    try FileManager.default.createDirectory(at: raceDir, withIntermediateDirectories: true)
    let solo = raceDir.appendingPathComponent("solo.md")
    try Data("solo".utf8).write(to: solo)
    var oldStat = stat()
    XCTAssertEqual(lstat(solo.path, &oldStat), 0)
    XCTAssertEqual(oldStat.st_nlink, 1)
    XCTAssertEqual(Darwin.link(solo.path, raceDir.appendingPathComponent("extra.md").path), 0)

    let raceFd = openDirFd(raceDir)
    defer { close(raceFd) }
    assertFailure(
      try HarnessFileConfinement.resolveActualEntryNameBytes(
        dirFd: raceFd, name: "SOLO.md", stat: oldStat, maxEntries: 16),
      .unreadable)
  }

  /// `resolveActualEntryNameBytes` が `FileId` 不一致を `.unreadable` で拒否し、
  /// ハードリンク走査の上限超過を既定の `.skillTooManyEntries` で返すことを守る。
  func testResolveActualEntryNameBytesChecksFileIdAndReportsSkillTooManyEntries() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("resolve-attrs", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let one = dir.appendingPathComponent("one.md")
    let two = dir.appendingPathComponent("two.md")
    try Data("1".utf8).write(to: one)
    try Data("2".utf8).write(to: two)
    var twoStat = stat()
    XCTAssertEqual(lstat(two.path, &twoStat), 0)

    let dirFd = openDirFd(dir)
    defer { close(dirFd) }
    assertFailure(
      try HarnessFileConfinement.resolveActualEntryNameBytes(
        dirFd: dirFd, name: "one.md", stat: twoStat, maxEntries: 16),
      .unreadable)

    let sub = dir.appendingPathComponent("sub", isDirectory: true)
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    let hl1 = sub.appendingPathComponent("hl1.md")
    let hl2 = sub.appendingPathComponent("hl2.md")
    try Data("hl".utf8).write(to: hl1)
    XCTAssertEqual(Darwin.link(hl1.path, hl2.path), 0)
    var hlStat = stat()
    XCTAssertEqual(lstat(hl1.path, &hlStat), 0)
    XCTAssertEqual(hlStat.st_nlink, 2)

    let subFd = openDirFd(sub)
    defer { close(subFd) }
    var succeeded = 0
    var overflowed = 0
    for name in ["hl1.md", "hl2.md"] {
      do {
        let bytes = try HarnessFileConfinement.resolveActualEntryNameBytes(
          dirFd: subFd, name: name, stat: hlStat, maxEntries: 1)
        XCTAssertEqual(bytes, Array(name.utf8))
        succeeded += 1
      } catch HarnessFileConfinement.Failure.skillTooManyEntries {
        overflowed += 1
      }
    }
    XCTAssertEqual(succeeded, 1, "readdir 先頭 1 件は上限内で受理")
    XCTAssertEqual(overflowed, 1, "2 件目は既定 overflowFailure の .skillTooManyEntries")
  }
}
