import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessFileConfinementTests {
  func testRepositorySubdirectoryOpensOnlyExactNamedRealDirectory() throws {
    let base = TestScratch.caseDir.appendingPathComponent("repo-subdir", isDirectory: true)
    let outside = base.appendingPathComponent("outside", isDirectory: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

    let linked = try makeRepository(base, "linked")
    try link(at: linked.appendingPathComponent(".orbe"), to: outside.path)
    let file = try makeRepository(base, "file")
    try Data("x".utf8).write(to: file.appendingPathComponent(".orbe"))
    let upper = try makeRepository(base, "upper")
    let upperOrbe = upper.appendingPathComponent(".ORBE", isDirectory: true)
    try FileManager.default.createDirectory(at: upperOrbe, withIntermediateDirectories: true)
    XCTAssertEqual(chmod(upperOrbe.path, 0o000), 0)
    defer { _ = chmod(upperOrbe.path, 0o700) }

    XCTAssertEqual(openOrbe(in: linked), "failed(symlinkRejected)")
    XCTAssertEqual(openOrbe(in: file), "failed(notADirectory)")
    let isCaseInsensitive = FileManager.default.fileExists(
      atPath: upper.appendingPathComponent(".orbe").path)
    if isCaseInsensitive {
      XCTAssertEqual(openOrbe(in: upper), "absent", "別表記を同じディレクトリとして開かない")
    }
  }

  func testExactCaseReadOfHardlinkedFileAcceptsOnlyExactName() throws {
    let boundary = TestScratch.caseDir.appendingPathComponent("hardlink", isDirectory: true)
    try FileManager.default.createDirectory(at: boundary, withIntermediateDirectories: true)
    let claude = boundary.appendingPathComponent("CLAUDE.md")
    try Data("shared".utf8).write(to: claude)
    XCTAssertEqual(Darwin.link(claude.path, boundary.appendingPathComponent("AGENTS.md").path), 0)

    for name in ["CLAUDE.md", "AGENTS.md"] {
      XCTAssertEqual(
        try HarnessFileConfinement.readConfinedFile(
          boundaryPath: boundary.path, relativePath: name, exactCase: true
        ).data,
        Data("shared".utf8), name)
    }
    guard FileManager.default.fileExists(atPath: boundary.appendingPathComponent("claude.md").path)
    else { throw XCTSkip("大文字小文字を区別するボリューム") }
    assertFailure(
      try HarnessFileConfinement.readConfinedFile(
        boundaryPath: boundary.path, relativePath: "claude.md", exactCase: true),
      .notFound)
  }

  func testConfinementHandlesPrependCharacterAndSecondHopSymlink() throws {
    let root = TestScratch.caseDir.appendingPathComponent("prepend-hop2", isDirectory: true)
    let boundary = root.appendingPathComponent("boundary", isDirectory: true)
    let accentOutside = root.appendingPathComponent("\u{0301}", isDirectory: true)
    try FileManager.default.createDirectory(
      at: boundary.appendingPathComponent("\u{0600}", isDirectory: true),
      withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: accentOutside, withIntermediateDirectories: true)
    try Data("leak".utf8).write(to: root.appendingPathComponent("secret.txt"))
    try Data("leak".utf8).write(to: accentOutside.appendingPathComponent("secret.md"))
    try Data("ok".utf8).write(to: boundary.appendingPathComponent("safe\u{0600}"))

    try link(at: boundary.appendingPathComponent("pre-esc.md"), to: "\u{0600}/../../secret.txt")
    try link(at: boundary.appendingPathComponent("hop2-esc.md"), to: "../\u{0301}/secret.md")
    try link(at: boundary.appendingPathComponent("hop1-esc.md"), to: "hop2-esc.md")
    try link(at: boundary.appendingPathComponent("hop2-slash.md"), to: "safe\u{0600}/")
    try link(at: boundary.appendingPathComponent("hop1-slash.md"), to: "hop2-slash.md")

    for (path, expected) in [
      ("pre-esc.md", HarnessFileConfinement.Failure.symlinkEscape),
      ("safe\u{0600}/", .notADirectory),
      ("hop1-esc.md", .symlinkEscape),
      ("hop1-slash.md", .notADirectory),
    ] {
      assertFailure(
        try HarnessFileConfinement.readConfinedFile(
          boundaryPath: boundary.path, relativePath: path),
        expected)
    }
  }

  private func makeRepository(_ base: URL, _ name: String) throws -> URL {
    let repository = base.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
    return repository
  }

  private func openOrbe(in repository: URL) -> String {
    let parentFd = open(repository.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard parentFd >= 0 else { return "parent-open-failed" }
    defer { close(parentFd) }
    switch HarnessFileConfinement.openRepositorySubdirectory(parentFd: parentFd, name: ".orbe") {
    case .opened(let fd):
      close(fd)
      return "opened"
    case .absent:
      return "absent"
    case .failed(let failure):
      return "failed(\(failure))"
    }
  }
}
