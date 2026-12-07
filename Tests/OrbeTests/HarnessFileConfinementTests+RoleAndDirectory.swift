import CryptoKit
import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `readRepositoryRole` の閉じ込め境界・`Prepend` / 2 ホップ目 symlink・直下生バイト照合・
/// 独立ディレクトリ FD 複製を守る。
extension HarnessFileConfinementTests {
  /// `readRepositoryRole` の正常系（通常・境界内相対 symlink + SHA-256）・異常系（脱出・非通常・壊れ・循環）・
  /// `initialHops: 1` の 40/41 ホップ境界・層バイト予算減算を守る。
  func testReadRepositoryRoleBoundariesHopLimitAndBudget() throws {
    let root = TestScratch.caseDir.appendingPathComponent("repo-role", isDirectory: true)
    let roles = root.appendingPathComponent("roles", isDirectory: true)
    let sub = roles.appendingPathComponent("sub", isDirectory: true)
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    let secret = root.appendingPathComponent("secret.md")
    try Data("secret".utf8).write(to: secret)
    try Data("role-body".utf8).write(to: roles.appendingPathComponent("normal.md"))
    try Data("nested-body".utf8).write(to: sub.appendingPathComponent("real.md"))
    try link(at: roles.appendingPathComponent("alias.md"), to: "sub/real.md")
    try link(at: roles.appendingPathComponent("abs.md"), to: secret.path)
    try link(at: roles.appendingPathComponent("up.md"), to: "../secret.md")
    try link(at: roles.appendingPathComponent("dirlink.md"), to: "sub")
    try link(at: roles.appendingPathComponent("broken.md"), to: "missing.md")
    try link(at: roles.appendingPathComponent("loop-a.md"), to: "loop-b.md")
    try link(at: roles.appendingPathComponent("loop-b.md"), to: "loop-a.md")
    try FileManager.default.createDirectory(
      at: roles.appendingPathComponent("dir.md"), withIntermediateDirectories: true)
    XCTAssertEqual(mkfifo(roles.appendingPathComponent("pipe.md").path, 0o600), 0)

    let fd = openDirFd(roles)
    defer { close(fd) }

    let normal = try HarnessFileConfinement.readRepositoryRole(
      rolesDirFd: fd, fileName: "normal.md")
    XCTAssertEqual(normal.data, Data("role-body".utf8))
    XCTAssertEqual(normal.digestSHA256, sha256Hex(normal.data))
    let alias = try HarnessFileConfinement.readRepositoryRole(rolesDirFd: fd, fileName: "alias.md")
    XCTAssertEqual(alias.data, Data("nested-body".utf8))
    XCTAssertEqual(alias.digestSHA256, sha256Hex(alias.data))

    for (name, expected) in [
      ("abs.md", HarnessFileConfinement.Failure.symlinkEscape),
      ("up.md", .symlinkEscape),
      ("dir.md", .notARegularFile),
      ("dirlink.md", .notARegularFile),
      ("pipe.md", .unsupportedFileType),
      ("broken.md", .brokenSymlink),
      ("loop-a.md", .symlinkLoop),
    ] {
      assertFailure(
        try HarnessFileConfinement.readRepositoryRole(rolesDirFd: fd, fileName: name), expected)
    }
    try assertRoleHopAndBudgetBoundaries(roles: roles, rolesFd: fd)
  }

  private func assertRoleHopAndBudgetBoundaries(roles: URL, rolesFd: Int32) throws {
    try Data("end".utf8).write(to: roles.appendingPathComponent("h0"))
    for step in 1...40 {
      try link(at: roles.appendingPathComponent("h\(step)"), to: "h\(step - 1)")
    }
    try link(at: roles.appendingPathComponent("r40.md"), to: "h39")
    try link(at: roles.appendingPathComponent("r41.md"), to: "h40")
    XCTAssertEqual(
      try HarnessFileConfinement.readRepositoryRole(rolesDirFd: rolesFd, fileName: "r40.md").data,
      Data("end".utf8), "initialHops: 1 を含め 40 ホップは受理")
    assertFailure(
      try HarnessFileConfinement.readRepositoryRole(rolesDirFd: rolesFd, fileName: "r41.md"),
      .symlinkLoop)

    var tight = 3
    XCTAssertThrowsError(
      try HarnessFileConfinement.readRepositoryRole(
        rolesDirFd: rolesFd, fileName: "normal.md", remainingBudget: &tight)
    ) { XCTAssertTrue($0 is HarnessFileConfinement.LayerBudgetExceeded) }
    XCTAssertLessThan(tight, 0)

    let overSize = HarnessFileConfinement.Limits.maxMarkdownBytes + 1
    try Data(count: overSize).write(to: roles.appendingPathComponent("over.md"))
    var budget = overSize - 1
    assertFailure(
      try HarnessFileConfinement.readRepositoryRole(
        rolesDirFd: rolesFd, fileName: "over.md", remainingBudget: &budget),
      .fileTooLarge)
    XCTAssertLessThan(budget, 0, "単一ファイル上限超過時も実読込バイトを予算から減算する")
  }

  /// `Prepend` 文字（`U+0600`）・直後末尾 `/`・2 ホップ目 symlink 展開でも UTF-8 バイト境界で閉じ込める。
  func testConfinementHandlesPrependTrailingSlashAndSecondHopSymlink() throws {
    let root = TestScratch.caseDir.appendingPathComponent("prepend-hop2", isDirectory: true)
    let boundary = root.appendingPathComponent("boundary", isDirectory: true)
    let prependDir = boundary.appendingPathComponent("\u{0600}", isDirectory: true)
    let accentOut = root.appendingPathComponent("\u{0301}", isDirectory: true)
    try FileManager.default.createDirectory(at: prependDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: accentOut, withIntermediateDirectories: true)
    try Data("leak".utf8).write(to: root.appendingPathComponent("secret.txt"))
    try Data("leak2".utf8).write(to: accentOut.appendingPathComponent("secret.md"))
    try Data("ok".utf8).write(to: boundary.appendingPathComponent("safe.md"))
    try Data("ok".utf8).write(to: boundary.appendingPathComponent("safe\u{0600}"))

    try link(at: boundary.appendingPathComponent("pre-esc.md"), to: "\u{0600}/../../secret.txt")
    try link(at: boundary.appendingPathComponent("hop2-esc.md"), to: "../\u{0301}/secret.md")
    try link(at: boundary.appendingPathComponent("hop1-esc.md"), to: "hop2-esc.md")
    try link(at: boundary.appendingPathComponent("hop2-slash.md"), to: "safe.md/")
    try link(at: boundary.appendingPathComponent("hop1-slash.md"), to: "hop2-slash.md")

    assertFailure(
      try HarnessFileConfinement.readConfinedFile(
        boundaryPath: boundary.path, relativePath: "pre-esc.md"),
      .symlinkEscape)
    assertFailure(
      try HarnessFileConfinement.readConfinedFile(
        boundaryPath: boundary.path, relativePath: "safe\u{0600}/"),
      .notADirectory)
    assertFailure(
      try HarnessFileConfinement.readConfinedFile(
        boundaryPath: boundary.path, relativePath: "hop1-esc.md"),
      .symlinkEscape)
    assertFailure(
      try HarnessFileConfinement.readConfinedFile(
        boundaryPath: boundary.path, relativePath: "hop1-slash.md"),
      .notADirectory)
  }

  /// `chmod 000` の `.ORBE` 非誤報、ハードリンクでの `exactCase` フォールバック、
  /// `hops > 0` のケース違い受理、および独立ディレクトリ FD 複製を守る。
  func testDirectoryOpenExactCaseHardlinkAndIndependentCloneFd() throws {
    let base = TestScratch.caseDir.appendingPathComponent("dir-exact", isDirectory: true)
    let repoUpper = base.appendingPathComponent("repo-upper", isDirectory: true)
    let upperOrbe = repoUpper.appendingPathComponent(".ORBE", isDirectory: true)
    try FileManager.default.createDirectory(at: upperOrbe, withIntermediateDirectories: true)
    if geteuid() != 0 {
      XCTAssertEqual(chmod(upperOrbe.path, 0o000), 0)
    }
    defer { _ = chmod(upperOrbe.path, 0o700) }
    let upperFd = openDirFd(repoUpper)
    defer { close(upperFd) }
    if case .absent = HarnessFileConfinement.openRepositorySubdirectory(
      parentFd: upperFd, name: ".orbe")
    {
    } else {
      XCTFail("chmod 000 の .ORBE は .permissionDenied でなく .absent")
    }

    try assertNonDirectoryOrbeRejected(base: base)
    try assertHardlinkAndExpandedCaseRules(base: base)
    try assertIndependentClonedDirectoryCursors(base: base)
  }

  private func assertNonDirectoryOrbeRejected(base: URL) throws {
    let repoFile = base.appendingPathComponent("repo-file", isDirectory: true)
    try FileManager.default.createDirectory(at: repoFile, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: repoFile.appendingPathComponent(".orbe"))
    let fileFd = openDirFd(repoFile)
    defer { close(fileFd) }
    if case .failed(.notADirectory) = HarnessFileConfinement.openRepositorySubdirectory(
      parentFd: fileFd, name: ".orbe")
    {
    } else {
      XCTFail("通常ファイル .orbe は .notADirectory")
    }

    let repoSym = base.appendingPathComponent("repo-sym", isDirectory: true)
    try FileManager.default.createDirectory(at: repoSym, withIntermediateDirectories: true)
    try link(at: repoSym.appendingPathComponent(".orbe"), to: base.path)
    let symFd = openDirFd(repoSym)
    defer { close(symFd) }
    if case .failed(.symlinkRejected) = HarnessFileConfinement.openRepositorySubdirectory(
      parentFd: symFd, name: ".orbe")
    {
    } else {
      XCTFail("symlink .orbe は .symlinkRejected")
    }
  }

  private func assertHardlinkAndExpandedCaseRules(base: URL) throws {
    let boundary = base.appendingPathComponent("hl", isDirectory: true)
    let sub = boundary.appendingPathComponent("sub", isDirectory: true)
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    let claude = boundary.appendingPathComponent("CLAUDE.md")
    try Data("hl-body".utf8).write(to: claude)
    XCTAssertEqual(Darwin.link(claude.path, boundary.appendingPathComponent("ALT.md").path), 0)
    XCTAssertEqual(
      try HarnessFileConfinement.readConfinedFile(
        boundaryPath: boundary.path, relativePath: "CLAUDE.md", exactCase: true
      ).data,
      Data("hl-body".utf8))
    assertFailure(
      try HarnessFileConfinement.readConfinedFile(
        boundaryPath: boundary.path, relativePath: "claude.md", exactCase: true),
      .notFound)

    try Data("sub-body".utf8).write(to: sub.appendingPathComponent("file.md"))
    try link(at: boundary.appendingPathComponent("rel.md"), to: "SUB/FILE.md")
    XCTAssertEqual(
      try HarnessFileConfinement.readConfinedFile(
        boundaryPath: boundary.path, relativePath: "rel.md", exactCase: true
      ).data,
      Data("sub-body".utf8), "hops > 0 の symlink 展開後は OS 規則で受理")
  }

  private func assertIndependentClonedDirectoryCursors(base: URL) throws {
    let dir = base.appendingPathComponent("clone", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let expected = Set((0..<6).map { "f\($0)" })
    for name in expected {
      FileManager.default.createFile(
        atPath: dir.appendingPathComponent(name).path, contents: Data())
    }
    let rootFd = openDirFd(dir)
    defer { close(rootFd) }
    let d1 = try HarnessFileConfinement.duplicateAndOpenDir(rootFd)
    defer { closedir(d1) }
    let d2 = try HarnessFileConfinement.duplicateAndOpenDir(rootFd)
    defer { closedir(d2) }

    var seen1: Set<String> = []
    var seen2: Set<String> = []
    while true {
      let step1 = try readNextName(d1, into: &seen1)
      let step2 = try readNextName(d2, into: &seen2)
      if !step1 && !step2 { break }
    }
    XCTAssertEqual(seen1, expected)
    XCTAssertEqual(seen2, expected)
  }

  private func readNextName(
    _ dir: UnsafeMutablePointer<DIR>, into seen: inout Set<String>
  ) throws -> Bool {
    guard let bytes = try HarnessFileConfinement.nextDirectoryEntryBytes(dir) else { return false }
    if !HarnessFileConfinement.isDotOrDotDot(bytes),
      let name = String(validating: bytes, as: UTF8.self)
    {
      seen.insert(name)
    }
    return true
  }

  private func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}
