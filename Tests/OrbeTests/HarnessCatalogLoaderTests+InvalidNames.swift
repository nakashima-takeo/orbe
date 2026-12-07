import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ユーザー層・リポジトリ層双方の不正名（予約名 `model` 含む）候補の
/// 本文 I/O 省略・名前診断のみの確定・層バイト予算保護を守る。
extension HarnessCatalogLoaderTests {
  func assertUserInvalidNameSkipsIO(base: URL) throws {
    let userSkills = base.appendingPathComponent("user-skills", isDirectory: true)
    let userRoles = base.appendingPathComponent("user-roles", isDirectory: true)
    // SKILL.md 不在の空ディレクトリ／ディレクトリ役割により、I/O 実行時は
    // .missingSkillFile / .notARegularFile へ変わることで非 I/O 確定を識別する。
    for name in ["ok-missing", "Bad", "model"] {
      try FileManager.default.createDirectory(
        at: userSkills.appendingPathComponent(name, isDirectory: true),
        withIntermediateDirectories: true)
    }
    for name in ["ok-dir.md", "Bad.md"] {
      try FileManager.default.createDirectory(
        at: userRoles.appendingPathComponent(name, isDirectory: true),
        withIntermediateDirectories: true)
    }
    let skillFd = openContainerFd(userSkills)
    defer { close(skillFd) }
    let roleFd = openContainerFd(userRoles)
    defer { close(roleFd) }

    for runtimeOnly in [false, true] {
      let loadedSkills = HarnessCatalogLoader.loadSkills(
        .init(
          dirFd: skillFd, containerPath: userSkills.path, source: .user, kind: .skills,
          scope: nil, config: .emptyAvailable, runtimeOnly: runtimeOnly))
      let skillsByName = Dictionary(
        uniqueKeysWithValues: loadedSkills.entries.map { ($0.name, $0) })
      XCTAssertEqual(skillsByName["Bad"]?.diagnostics.map(\.code), [.invalidSkillName("Bad")])
      XCTAssertEqual(skillsByName["model"]?.diagnostics.map(\.code), [.reservedSkillName("model")])
      XCTAssertEqual(skillsByName["ok-missing"]?.diagnostics.map(\.code), [.missingSkillFile])

      let loadedRoles = HarnessCatalogLoader.loadRoles(
        .init(
          dirFd: roleFd, containerPath: userRoles.path, source: .user, kind: .roles,
          scope: nil, config: .emptyAvailable, runtimeOnly: runtimeOnly))
      let rolesByName = Dictionary(uniqueKeysWithValues: loadedRoles.entries.map { ($0.name, $0) })
      XCTAssertEqual(rolesByName["Bad"]?.diagnostics.map(\.code), [.invalidRoleName("Bad")])
      XCTAssertEqual(rolesByName["ok-dir"]?.diagnostics.map(\.code), [.notARegularFile])
    }
  }

  /// ユーザー層 `load()` で不正名の大容量役割群（16 MiB 超）が本文 I/O を省略し、
  /// 後続の正常ユーザー役割を取りこぼさないことを守る。
  func testUserLayerInvalidNameRolesSkipIOAndPreserveBudget() throws {
    let base = TestScratch.caseDir.appendingPathComponent("user-invalid-budget", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let roles = userRoot.appendingPathComponent("roles", isDirectory: true)
    let pad = Data("---\ndescription: big\n---\n".utf8) + Data(repeating: 0x62, count: 1_000_000)
    try writeHardlinkedCopies(in: roles, prefix: "Bad-", count: 17, data: pad)
    try writeRole(at: roles.appendingPathComponent("z-ok.md"), description: "keep")

    let catalog = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: nil, workspaceId: nil, config: .emptyAvailable)
    XCTAssertFalse(catalog.full.userRolesIncomplete)
    XCTAssertEqual(catalog.full.layerDiagnostics, [])
    XCTAssertEqual(catalog.runtime.roles.map(\.name), ["z-ok"])
    let bad = try XCTUnwrap(catalog.full.roles.first { $0.name == "Bad-00" })
    XCTAssertEqual(bad.diagnostics.map(\.code), [.invalidRoleName("Bad-00")])
  }

  /// リポジトリ層 `load()` で不正名・予約名 `model` 候補が本文 I/O を省略して名前診断のみ確定し、
  /// `digestSHA256 == nil`・`untrustedReason`（DB 可 `.digestUnavailable` / DB 不可 `.storeUnavailable`）・
  /// `validity == .invalid`・`canTrust == false` となり、後続の正常な未信頼候補を予算から追い出さない。
  func testRepositoryLayerInvalidNamesSkipIOAndPreserveBudget() throws {
    let base = TestScratch.caseDir.appendingPathComponent("repo-invalid-budget", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repoRoot = base.appendingPathComponent("repo", isDirectory: true)
    let skills = repoRoot.appendingPathComponent(".orbe/skills", isDirectory: true)
    let roles = repoRoot.appendingPathComponent(".orbe/roles", isDirectory: true)

    // SKILL.md 不在ディレクトリ／ディレクトリ役割により、I/O 実行時は
    // .missingSkillFile / .notARegularFile になることで非 I/O 確定を識別する。
    for name in ["ok-missing", "Bad", "model"] {
      try FileManager.default.createDirectory(
        at: skills.appendingPathComponent(name, isDirectory: true),
        withIntermediateDirectories: true)
    }
    for name in ["ok-dir.md", "Bad.md"] {
      try FileManager.default.createDirectory(
        at: roles.appendingPathComponent(name, isDirectory: true),
        withIntermediateDirectories: true)
    }
    let pad = Data("---\ndescription: big\n---\n".utf8) + Data(repeating: 0x62, count: 1_000_000)
    try writeHardlinkedCopies(in: roles, prefix: "NOTES-", count: 17, data: pad)
    try writeRole(at: roles.appendingPathComponent("z-ok.md"), description: "keep")

    let cases: [(HarnessConfigSnapshot, HarnessUntrustedReason)] = [
      (.emptyAvailable, .digestUnavailable),
      (.unavailable(reason: "locked"), .storeUnavailable),
    ]
    for (config, expectedReason) in cases {
      try assertRepositoryInvalidNameSnapshot(
        userRoot: userRoot, repoPath: repoRoot.path, config: config, expectedReason: expectedReason)
    }
  }

  private func assertRepositoryInvalidNameSnapshot(
    userRoot: URL,
    repoPath: String,
    config: HarnessConfigSnapshot,
    expectedReason: HarnessUntrustedReason
  ) throws {
    let catalog = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repoPath, workspaceId: nil, config: config)
    let rt = HarnessCatalogLoader.loadRuntime(
      userRoot: userRoot, repositoryPath: repoPath, workspaceId: nil, config: config)

    XCTAssertEqual(catalog.runtime, rt.runtime)
    XCTAssertFalse(catalog.full.repositorySkillsIncomplete)
    XCTAssertFalse(catalog.full.repositorySkillsContentIncomplete)
    XCTAssertFalse(catalog.full.repositoryRolesIncomplete)
    XCTAssertFalse(catalog.full.repositoryRolesContentIncomplete)
    XCTAssertEqual(catalog.full.layerDiagnostics, [])
    XCTAssertEqual(catalog.full.skippedRepositorySkills, [])
    XCTAssertEqual(catalog.full.skippedRepositoryRoles, [])

    let skillsByName = Dictionary(uniqueKeysWithValues: catalog.full.skills.map { ($0.name, $0) })
    let badSkill = try XCTUnwrap(skillsByName["Bad"])
    assertSkippedInvalidSkill(badSkill, code: .invalidSkillName("Bad"), reason: expectedReason)
    let modelSkill = try XCTUnwrap(skillsByName["model"])
    assertSkippedInvalidSkill(modelSkill, code: .reservedSkillName("model"), reason: expectedReason)
    XCTAssertEqual(skillsByName["ok-missing"]?.diagnostics.map(\.code), [.missingSkillFile])

    let rolesByName = Dictionary(uniqueKeysWithValues: catalog.full.roles.map { ($0.name, $0) })
    let badRole = try XCTUnwrap(rolesByName["Bad"])
    assertSkippedInvalidRole(badRole, code: .invalidRoleName("Bad"), reason: expectedReason)
    let noteRole = try XCTUnwrap(rolesByName["NOTES-00"])
    assertSkippedInvalidRole(noteRole, code: .invalidRoleName("NOTES-00"), reason: expectedReason)
    XCTAssertEqual(rolesByName["ok-dir"]?.diagnostics.map(\.code), [.notARegularFile])

    let validTail = try XCTUnwrap(rolesByName["z-ok"])
    XCTAssertEqual(validTail.validity, .valid)
    XCTAssertEqual(validTail.canTrust, config.isAvailable)
    XCTAssertNotNil(validTail.digestSHA256)
  }

  private func assertSkippedInvalidSkill(
    _ entry: HarnessSkillCatalogEntry,
    code: HarnessCatalogDiagnosticCode,
    reason: HarnessUntrustedReason
  ) {
    XCTAssertEqual(entry.diagnostics.map(\.code), [code])
    XCTAssertNil(entry.digestSHA256)
    XCTAssertEqual(entry.untrustedReason, reason)
    XCTAssertEqual(entry.validity, .invalid)
    XCTAssertFalse(entry.canTrust)
  }

  private func assertSkippedInvalidRole(
    _ entry: HarnessRoleCatalogEntry,
    code: HarnessCatalogDiagnosticCode,
    reason: HarnessUntrustedReason
  ) {
    XCTAssertEqual(entry.diagnostics.map(\.code), [code])
    XCTAssertNil(entry.digestSHA256)
    XCTAssertEqual(entry.untrustedReason, reason)
    XCTAssertEqual(entry.validity, .invalid)
    XCTAssertFalse(entry.canTrust)
  }
}
