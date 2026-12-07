import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// スキルディレクトリの 3 色 DFS 閉路検査・決定論的マニフェスト SHA-256・走査上限・
/// APFS 大文字小文字一致を守る。
extension HarnessFileConfinementTests {
  /// 自己ループ・祖先ループ・相互兄弟ループを拒否し、非循環ダイヤモンド symlink は許可する。
  func testSkillWalkRejectsDirectoryCyclesAndAllowsDiamond() throws {
    let skills = TestScratch.caseDir.appendingPathComponent("cycles", isDirectory: true)

    let selfSkill = try makeSkill(in: skills, name: "self-loop")
    try link(at: selfSkill.appendingPathComponent("here"), to: ".")
    assertFailure(try readSkill(in: skills, name: "self-loop"), .symlinkLoop)

    let upSkill = try makeSkill(in: skills, name: "parent-loop")
    let sub = upSkill.appendingPathComponent("sub", isDirectory: true)
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    try link(at: sub.appendingPathComponent("back"), to: "..")
    assertFailure(try readSkill(in: skills, name: "parent-loop"), .symlinkLoop)

    let mutual = try makeSkill(in: skills, name: "mutual-loop")
    let dirA = mutual.appendingPathComponent("a", isDirectory: true)
    let dirB = mutual.appendingPathComponent("b", isDirectory: true)
    try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
    try link(at: dirA.appendingPathComponent("to_b"), to: "../b")
    try link(at: dirB.appendingPathComponent("to_a"), to: "../a")
    assertFailure(try readSkill(in: skills, name: "mutual-loop"), .symlinkLoop)

    let diamond = try makeSkill(in: skills, name: "diamond")
    let shared = diamond.appendingPathComponent("shared", isDirectory: true)
    let left = diamond.appendingPathComponent("left", isDirectory: true)
    let right = diamond.appendingPathComponent("right", isDirectory: true)
    for d in [shared, left, right] {
      try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    }
    try Data("x".utf8).write(to: shared.appendingPathComponent("note.txt"))
    try link(at: left.appendingPathComponent("ref"), to: "../shared")
    try link(at: right.appendingPathComponent("ref"), to: "../shared")
    let result = try readSkill(in: skills, name: "diamond")
    XCTAssertEqual(result.digestSHA256.count, 64)
  }

  /// マニフェスト SHA-256 は `mtime` と配置先に依存せず、本体・付属ファイル・隠しファイル・
  /// 空ディレクトリ・相対 symlink 表記・実行権限ビットの単独変更すべてで変化する。
  func testSkillManifestDigestIsDeterministicAndSensitiveToEveryElement() throws {
    let skills = TestScratch.caseDir.appendingPathComponent("manifest", isDirectory: true)
    let a = try makeSkill(in: skills, name: "alpha", body: "v1")
    let b = try makeSkill(in: skills, name: "beta", body: "v1")
    try Data("helper".utf8).write(to: a.appendingPathComponent("run.sh"))
    try Data("helper".utf8).write(to: b.appendingPathComponent("run.sh"))
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1_000_000)],
      ofItemAtPath: b.appendingPathComponent("run.sh").path)

    let baseDigest = try readSkill(in: skills, name: "alpha").digestSHA256
    XCTAssertEqual(
      try readSkill(in: skills, name: "beta").digestSHA256, baseDigest,
      "mtime・別ディレクトリでも同一内容なら SHA-256 一致")

    var seen: Set<String> = [baseDigest]

    try Data("v2".utf8).write(to: a.appendingPathComponent("SKILL.md"))
    let afterBody = try readSkill(in: skills, name: "alpha").digestSHA256
    XCTAssertTrue(seen.insert(afterBody).inserted, "SKILL.md 1 バイト変更で変化")

    try Data("helpeR".utf8).write(to: a.appendingPathComponent("run.sh"))
    let afterHelper = try readSkill(in: skills, name: "alpha").digestSHA256
    XCTAssertTrue(seen.insert(afterHelper).inserted, "付属ファイル 1 バイト変更で変化")

    try Data("k=1".utf8).write(to: a.appendingPathComponent(".hidden"))
    let afterHidden = try readSkill(in: skills, name: "alpha").digestSHA256
    XCTAssertTrue(seen.insert(afterHidden).inserted, "隠しファイル追加で変化")

    let emptyDir = a.appendingPathComponent("empty", isDirectory: true)
    try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
    let afterEmpty = try readSkill(in: skills, name: "alpha").digestSHA256
    XCTAssertTrue(seen.insert(afterEmpty).inserted, "空ディレクトリ追加で変化")

    let relLink = a.appendingPathComponent("alias.sh")
    try link(at: relLink, to: "run.sh")
    let afterLink1 = try readSkill(in: skills, name: "alpha").digestSHA256
    XCTAssertTrue(seen.insert(afterLink1).inserted, "相対 symlink 追加で変化")

    try FileManager.default.removeItem(at: relLink)
    try link(at: relLink, to: "./run.sh")
    let afterLink2 = try readSkill(in: skills, name: "alpha").digestSHA256
    XCTAssertTrue(seen.insert(afterLink2).inserted, "同一実体でも symlink 表記変更で変化")

    XCTAssertEqual(chmod(a.appendingPathComponent("run.sh").path, 0o755), 0)
    let afterExec = try readSkill(in: skills, name: "alpha").digestSHA256
    XCTAssertTrue(seen.insert(afterExec).inserted, "実行権限ビット変更で変化")
  }

  /// `SKILL.md` がスキル内相対 symlink でも本文回収とリンク先改変検知ができ、
  /// 大文字小文字非区別 APFS 上で `skill.md` は `.missingSkillFile` で拒否される。
  func testSkillMarkdownSymlinkCaptureAndExactCase() throws {
    let skills = TestScratch.caseDir.appendingPathComponent("skillmd-link", isDirectory: true)
    let s = skills.appendingPathComponent("linked", isDirectory: true)
    let docs = s.appendingPathComponent("docs", isDirectory: true)
    try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
    let target = docs.appendingPathComponent("main.md")
    try Data("first".utf8).write(to: target)
    try link(at: s.appendingPathComponent("SKILL.md"), to: "docs/main.md")

    let first = try readSkill(in: skills, name: "linked")
    XCTAssertEqual(first.skillMarkdownData, Data("first".utf8))
    try Data("second".utf8).write(to: target)
    let second = try readSkill(in: skills, name: "linked")
    XCTAssertEqual(second.skillMarkdownData, Data("second".utf8))
    XCTAssertNotEqual(first.digestSHA256, second.digestSHA256)

    let lower = skills.appendingPathComponent("lower", isDirectory: true)
    try FileManager.default.createDirectory(at: lower, withIntermediateDirectories: true)
    try Data("body".utf8).write(to: lower.appendingPathComponent("skill.md"))
    assertFailure(try readSkill(in: skills, name: "lower"), .missingSkillFile)
  }

  /// エントリ数（1,024 / 1,025）・再帰深さ（32 / 33）・`SKILL.md` 1 MiB・総サイズ 16 MiB の各上限を守る。
  func testSkillWalkEnforcesEntryDepthAndSizeLimits() throws {
    let skills = TestScratch.caseDir.appendingPathComponent("walk-limits", isDirectory: true)

    let many = try makeSkill(in: skills, name: "many")
    for idx in 1..<HarnessFileConfinement.Limits.maxSkillEntries {
      FileManager.default.createFile(
        atPath: many.appendingPathComponent("f\(idx)").path, contents: Data())
    }
    _ = try readSkill(in: skills, name: "many")
    FileManager.default.createFile(
      atPath: many.appendingPathComponent("overflow").path, contents: Data())
    assertFailure(try readSkill(in: skills, name: "many"), .skillTooManyEntries)

    let deep = try makeSkill(in: skills, name: "deep")
    var cursor = deep
    for level in 1...HarnessFileConfinement.Limits.maxSkillDepth {
      cursor = cursor.appendingPathComponent("d\(level)", isDirectory: true)
    }
    try FileManager.default.createDirectory(at: cursor, withIntermediateDirectories: true)
    _ = try readSkill(in: skills, name: "deep")
    try FileManager.default.createDirectory(
      at: cursor.appendingPathComponent("too-deep", isDirectory: true),
      withIntermediateDirectories: true)
    assertFailure(try readSkill(in: skills, name: "deep"), .skillDepthExceeded)

    let bigMd = try makeSkill(in: skills, name: "big-md")
    try Data(count: HarnessFileConfinement.Limits.maxMarkdownBytes + 1)
      .write(to: bigMd.appendingPathComponent("SKILL.md"))
    assertFailure(try readSkill(in: skills, name: "big-md"), .fileTooLarge)

    let bigSkill = try makeSkill(in: skills, name: "big-skill", body: "x")
    try Data(count: HarnessFileConfinement.Limits.maxSkillTotalBytes)
      .write(to: bigSkill.appendingPathComponent("blob.bin"))
    assertFailure(try readSkill(in: skills, name: "big-skill"), .skillTooLarge)
  }

  private struct SkillFailureCase {
    let name: String
    let expected: HarnessFileConfinement.Failure
    let setup: (URL) throws -> Void
  }

  /// スキルルート・付属 symlink・`SKILL.md`（通常／symlink）の脱出・種別不正・壊れ・
  /// 40/41 ホップ境界を拒否する。
  func testReadRepositorySkillRejectsRootAndNestedEscapesAndInvalidTargets() throws {
    let skills = TestScratch.caseDir.appendingPathComponent("skill-invalid", isDirectory: true)
    let sibling = try makeSkill(in: skills, name: "sibling", body: "secret")
    let outside = sibling.appendingPathComponent("secret.txt")
    try Data("secret".utf8).write(to: outside)

    try link(at: skills.appendingPathComponent("root-link"), to: "sibling")
    try Data("file".utf8).write(to: skills.appendingPathComponent("root-file"))
    assertFailure(try readSkill(in: skills, name: "root-link"), .symlinkRejected)
    assertFailure(try readSkill(in: skills, name: "root-file"), .unsupportedFileType)

    let auxCases: [SkillFailureCase] = [
      .init(name: "aux-sibling", expected: .symlinkEscape) {
        try self.link(at: $0.appendingPathComponent("x"), to: "../sibling/secret.txt")
      },
      .init(name: "aux-abs", expected: .symlinkEscape) {
        try self.link(at: $0.appendingPathComponent("x"), to: outside.path)
      },
      .init(name: "aux-broken", expected: .brokenSymlink) {
        try self.link(at: $0.appendingPathComponent("x"), to: "missing")
      },
      .init(name: "aux-fifo", expected: .unsupportedFileType) {
        XCTAssertEqual(mkfifo($0.appendingPathComponent("p").path, 0o600), 0)
        try self.link(at: $0.appendingPathComponent("x"), to: "p")
      },
    ]
    for item in auxCases {
      try item.setup(try makeSkill(in: skills, name: item.name))
      assertFailure(try readSkill(in: skills, name: item.name), item.expected)
    }

    try assertSkillMarkdownInvalidTargets(in: skills, outside: outside)
    try assertSkillSymlinkHopBoundaries(in: skills)
  }

  private func assertSkillMarkdownInvalidTargets(in skills: URL, outside: URL) throws {
    let mdCases: [SkillFailureCase] = [
      .init(name: "md-dir", expected: .notARegularFile) {
        try FileManager.default.createDirectory(
          at: $0.appendingPathComponent("SKILL.md"), withIntermediateDirectories: true)
      },
      .init(name: "md-fifo", expected: .unsupportedFileType) {
        XCTAssertEqual(mkfifo($0.appendingPathComponent("SKILL.md").path, 0o600), 0)
      },
      .init(name: "md-link-sib", expected: .symlinkEscape) {
        try self.link(at: $0.appendingPathComponent("SKILL.md"), to: "../sibling/SKILL.md")
      },
      .init(name: "md-link-abs", expected: .symlinkEscape) {
        try self.link(at: $0.appendingPathComponent("SKILL.md"), to: outside.path)
      },
      .init(name: "md-link-broken", expected: .brokenSymlink) {
        try self.link(at: $0.appendingPathComponent("SKILL.md"), to: "missing.md")
      },
      .init(name: "md-link-dir", expected: .notARegularFile) {
        try FileManager.default.createDirectory(
          at: $0.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try self.link(at: $0.appendingPathComponent("SKILL.md"), to: "sub")
      },
      .init(name: "md-link-fifo", expected: .unsupportedFileType) {
        XCTAssertEqual(mkfifo($0.appendingPathComponent("pipe").path, 0o600), 0)
        try self.link(at: $0.appendingPathComponent("SKILL.md"), to: "pipe")
      },
      .init(name: "md-link-self", expected: .symlinkLoop) {
        try self.link(at: $0.appendingPathComponent("SKILL.md"), to: "SKILL.md")
      },
    ]
    for item in mdCases {
      let dir = skills.appendingPathComponent(item.name, isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try item.setup(dir)
      assertFailure(try readSkill(in: skills, name: item.name), item.expected)
    }

    let bigDir = skills.appendingPathComponent("md-link-big", isDirectory: true)
    try FileManager.default.createDirectory(at: bigDir, withIntermediateDirectories: true)
    let overSize = HarnessFileConfinement.Limits.maxMarkdownBytes + 1
    try Data(count: overSize).write(to: bigDir.appendingPathComponent("real.md"))
    try link(at: bigDir.appendingPathComponent("SKILL.md"), to: "real.md")
    let fd = openDirFd(skills)
    defer { close(fd) }
    var budget = overSize - 1
    assertFailure(
      try HarnessFileConfinement.readRepositorySkill(
        skillsDirFd: fd, directoryName: "md-link-big", remainingBudget: &budget),
      .fileTooLarge)
    XCTAssertLessThan(budget, 0, "symlink SKILL.md 超過時も単一ストリーム読込分を予算から減算する")
  }

  private func assertSkillSymlinkHopBoundaries(in skills: URL) throws {
    let okMd = skills.appendingPathComponent("md-h40", isDirectory: true)
    try FileManager.default.createDirectory(at: okMd, withIntermediateDirectories: true)
    try Data("ok".utf8).write(to: okMd.appendingPathComponent("h0"))
    for step in 1...40 {
      try link(at: okMd.appendingPathComponent("h\(step)"), to: "h\(step - 1)")
    }
    try link(at: okMd.appendingPathComponent("SKILL.md"), to: "h39")
    XCTAssertEqual(try readSkill(in: skills, name: "md-h40").skillMarkdownData, Data("ok".utf8))
    try FileManager.default.removeItem(at: okMd.appendingPathComponent("SKILL.md"))
    try link(at: okMd.appendingPathComponent("SKILL.md"), to: "h40")
    assertFailure(try readSkill(in: skills, name: "md-h40"), .symlinkLoop)

    let auxHop = try makeSkill(in: skills, name: "aux-hop")
    try Data("ok".utf8).write(to: auxHop.appendingPathComponent("h0"))
    for step in 1...40 {
      try link(at: auxHop.appendingPathComponent("h\(step)"), to: "h\(step - 1)")
    }
    try link(at: auxHop.appendingPathComponent("a"), to: "h39")
    _ = try readSkill(in: skills, name: "aux-hop")
    try FileManager.default.removeItem(at: auxHop.appendingPathComponent("a"))
    try link(at: auxHop.appendingPathComponent("a"), to: "h40")
    assertFailure(try readSkill(in: skills, name: "aux-hop"), .symlinkLoop)
  }

  /// 先頭 UTF-8 BOM 名（`\u{FEFF}..`）の脱出防止、`SKILL.md` symlink の経由ディレクトリ／中間リンク／
  /// ケース違い照合、ハードリンク＋ケース違い fail-closed、および層バイト予算減算を守る。
  func testReadRepositorySkillPreservesBomNamesTracesSymlinksAndTracksBudget() throws {
    let skills = TestScratch.caseDir.appendingPathComponent("skill-bom-trace", isDirectory: true)
    try FileManager.default.createDirectory(at: skills, withIntermediateDirectories: true)
    try Data("parent-secret".utf8).write(to: skills.appendingPathComponent("secret.txt"))

    let bomSkill = try makeSkill(in: skills, name: "bom-dir", body: "bom-ok")
    let bomDotDot = bomSkill.appendingPathComponent("\u{FEFF}..", isDirectory: true)
    try FileManager.default.createDirectory(at: bomDotDot, withIntermediateDirectories: true)
    try Data("inside".utf8).write(to: bomDotDot.appendingPathComponent("note.txt"))
    XCTAssertEqual(
      try readSkill(in: skills, name: "bom-dir").skillMarkdownData, Data("bom-ok".utf8))
    try link(at: bomSkill.appendingPathComponent("bom-link"), to: "\u{FEFF}../secret.txt")
    assertFailure(try readSkill(in: skills, name: "bom-dir"), .brokenSymlink)

    let traced = skills.appendingPathComponent("traced", isDirectory: true)
    let dirB = traced.appendingPathComponent("a/b", isDirectory: true)
    let dirC = traced.appendingPathComponent("a/c", isDirectory: true)
    try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dirC, withIntermediateDirectories: true)
    try Data("via-pop".utf8).write(to: dirC.appendingPathComponent("main.md"))
    try link(at: traced.appendingPathComponent("mid"), to: "a/b/../c/MAIN.md")
    try link(at: traced.appendingPathComponent("SKILL.md"), to: "mid")
    let tracedResult = try readSkill(in: skills, name: "traced")
    XCTAssertEqual(tracedResult.skillMarkdownData, Data("via-pop".utf8))

    let ambiguous = skills.appendingPathComponent("ambig-hl", isDirectory: true)
    try FileManager.default.createDirectory(at: ambiguous, withIntermediateDirectories: true)
    let alias1 = ambiguous.appendingPathComponent("alias1.md")
    try Data("hl".utf8).write(to: alias1)
    XCTAssertEqual(Darwin.link(alias1.path, ambiguous.appendingPathComponent("alias2.md").path), 0)
    try link(at: ambiguous.appendingPathComponent("SKILL.md"), to: "ALIAS1.md")
    assertFailure(try readSkill(in: skills, name: "ambig-hl"), .unreadable)

    let fd = openDirFd(skills)
    defer { close(fd) }
    var budget = 2
    XCTAssertThrowsError(
      try HarnessFileConfinement.readRepositorySkill(
        skillsDirFd: fd, directoryName: "traced", remainingBudget: &budget)
    ) { XCTAssertTrue($0 is HarnessFileConfinement.LayerBudgetExceeded) }
    XCTAssertLessThan(budget, 0)
  }

  private func makeSkill(in skillsDir: URL, name: String, body: String = "body") throws -> URL {
    let dir = skillsDir.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data(body.utf8).write(to: dir.appendingPathComponent("SKILL.md"))
    return dir
  }
}
