import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessCatalogLoader` の 2 層 Orbe 専用探索・非作成・ユーザー層 dotfiles symlink 追従・
/// リポジトリ層閉じ込め・障害隔離・有界走査・信頼付与〜改変復帰の E2E ライフサイクルを守る。
///
/// 壊れると何が起きるか: `.claude/` 等他ツールの定義が勝手に読まれる、読込だけでフォルダが作られる、
/// 1 ファイルの不備で他定義が消える、または 1 バイト改変したリポジトリスキルが信頼済みのまま実行される。
final class HarnessCatalogLoaderTests: OrbeTestCase {
  /// 不在時は同梱ゼロ・フォルダ非作成で、`.claude` / `.agents` / `.codex` は一切読まない。
  func testLoadReadsOnlyOrbeFoldersWithoutCreatingDirectories() throws {
    let base = TestScratch.caseDir.appendingPathComponent("orbe-only", isDirectory: true)
    let userRoot = base.appendingPathComponent("home-missing", isDirectory: true)
    let repoRoot = base.appendingPathComponent("repo", isDirectory: true)
    for foreign in [".claude/skills/x", ".agents/skills/y", ".codex/skills/z"] {
      try writeSkill(at: repoRoot.appendingPathComponent(foreign), name: String(foreign.suffix(1)))
    }

    let catalog = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, config: .emptyAvailable)
    XCTAssertEqual(catalog.full.skills, [])
    XCTAssertEqual(catalog.full.roles, [])
    XCTAssertEqual(catalog.full.layerDiagnostics, [])
    XCTAssertFalse(FileManager.default.fileExists(atPath: userRoot.path), "userRoot を作成しない")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: repoRoot.appendingPathComponent(".orbe").path),
      ".orbe を作成しない")
  }

  /// ユーザー層は dotfiles symlink を追従し、壊れ symlink は診断、隠しファイル・非 `.md`・通常ファイルは無視する。
  func testUserLayerFollowsDotfilesSymlinksAndSkipsNoise() throws {
    let base = TestScratch.caseDir.appendingPathComponent("user-dot", isDirectory: true)
    let dotfiles = base.appendingPathComponent("dotfiles", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    try writeSkill(at: dotfiles.appendingPathComponent("dot-skill"), name: "dot-skill")
    let dotRole = dotfiles.appendingPathComponent("dot-role.md")
    try writeRole(at: dotRole, description: "from dotfiles")
    let readme = dotfiles.appendingPathComponent("README.md")
    try Data("ignore".utf8).write(to: readme)

    let skillsDir = userRoot.appendingPathComponent("skills", isDirectory: true)
    let rolesDir = userRoot.appendingPathComponent("roles", isDirectory: true)
    try FileManager.default.createDirectory(at: skillsDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: rolesDir, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: skillsDir.appendingPathComponent("dot-skill").path,
      withDestinationPath: dotfiles.appendingPathComponent("dot-skill").path)
    try FileManager.default.createSymbolicLink(
      atPath: skillsDir.appendingPathComponent("readme-link").path,
      withDestinationPath: readme.path)
    try FileManager.default.createSymbolicLink(
      atPath: skillsDir.appendingPathComponent("broken-skill").path,
      withDestinationPath: dotfiles.appendingPathComponent("missing").path)
    try Data("note".utf8).write(to: skillsDir.appendingPathComponent("README.md"))
    try Data("hidden".utf8).write(to: skillsDir.appendingPathComponent(".hidden"))

    try FileManager.default.createSymbolicLink(
      atPath: rolesDir.appendingPathComponent("dot-role.md").path,
      withDestinationPath: dotRole.path)
    try writeRole(at: rolesDir.appendingPathComponent("UPPER.MD"), description: "ignored")
    try writeRole(at: rolesDir.appendingPathComponent(".secret.md"), description: "ignored")

    let catalog = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: nil, workspaceId: nil, config: .emptyAvailable)
    XCTAssertEqual(catalog.runtime.skills.map(\.name), ["dot-skill"])
    XCTAssertEqual(catalog.runtime.roles.map(\.name), ["dot-role"])
    XCTAssertEqual(catalog.full.skills.map(\.name), ["broken-skill", "dot-skill"])
    XCTAssertEqual(catalog.full.skills[0].diagnostics.first?.code, .brokenSymlink)
    XCTAssertNil(catalog.full.skills[1].digestSHA256, "ユーザー層は digest nil")
  }

  /// リポジトリ層の symlink コンテナ拒否（`skills`/`roles` 独立）・`name` 不一致のキー隔離・不正パスを守る。
  func testRepositoryIsolationNameMismatchKeyingAndInvalidRepositoryPath() throws {
    let base = TestScratch.caseDir.appendingPathComponent("repo-iso", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    try writeSkill(at: userRoot.appendingPathComponent("skills/ok"), name: "ok")

    // 1. 不正 repositoryPath（相対）でもユーザー層は生き、リポジトリ層双方のみ incomplete。
    let badPath = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: "relative/repo", workspaceId: nil, config: .emptyAvailable
    )
    XCTAssertEqual(badPath.runtime.skills.map(\.name), ["ok"])
    XCTAssertTrue(badPath.full.repositorySkillsIncomplete)
    XCTAssertTrue(badPath.full.repositoryRolesIncomplete)
    XCTAssertEqual(badPath.full.layerDiagnostics.first?.diagnostic.code, .invalidEntryName)

    // 2. skills/ 正常 + roles/ が symlink → roles のみ incomplete、wrong-dir は target を汚染しない。
    let repo = base.appendingPathComponent("repo", isDirectory: true)
    let skills = repo.appendingPathComponent(".orbe/skills", isDirectory: true)
    let outsideRoles = base.appendingPathComponent("outside-roles", isDirectory: true)
    try FileManager.default.createDirectory(at: outsideRoles, withIntermediateDirectories: true)
    try writeSkill(at: skills.appendingPathComponent("target"), name: "target")
    try writeSkill(at: skills.appendingPathComponent("wrong-dir"), name: "target")
    try FileManager.default.createSymbolicLink(
      atPath: skills.appendingPathComponent("sym-skill").path,
      withDestinationPath: outsideRoles.path)
    try FileManager.default.createSymbolicLink(
      atPath: repo.appendingPathComponent(".orbe/roles").path,
      withDestinationPath: outsideRoles.path)

    let loaded = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repo.path, workspaceId: nil, config: .emptyAvailable)
    XCTAssertFalse(loaded.full.repositorySkillsIncomplete)
    XCTAssertTrue(loaded.full.repositoryRolesIncomplete)
    let repoSkills = Dictionary(
      uniqueKeysWithValues: loaded.full.skills
        .filter { $0.source == .repository }
        .map { ($0.name, $0) })
    XCTAssertEqual(repoSkills["target"]?.validity, .valid, "wrong-dir の name: target に汚染されない")
    XCTAssertEqual(
      repoSkills["wrong-dir"]?.diagnostics.first?.code,
      .skillNameMismatch(expected: "wrong-dir", actual: "target"))
    XCTAssertEqual(repoSkills["sym-skill"]?.diagnostics.first?.code, .symlinkRejected)
  }

  /// 層走査の候補上限（512）と生エントリ上限（4,096）で `incomplete = true` と `.entryLimitExceeded` が立つ。
  func testLayerScanEnforcesCandidateAndRawEntryLimits() throws {
    let base = TestScratch.caseDir.appendingPathComponent("scan-limits", isDirectory: true)
    let userCand = base.appendingPathComponent("cand", isDirectory: true)
    let rolesCand = userCand.appendingPathComponent("roles", isDirectory: true)
    try FileManager.default.createDirectory(at: rolesCand, withIntermediateDirectories: true)
    let body = Data("---\ndescription: d\n---\n".utf8)
    for idx in 0..<(HarnessFileConfinement.Limits.maxLayerCandidates + 1) {
      let name = String(format: "r%04d.md", idx)
      FileManager.default.createFile(
        atPath: rolesCand.appendingPathComponent(name).path, contents: body)
    }
    let candCat = HarnessCatalogLoader.load(
      userRoot: userCand, repositoryPath: nil, workspaceId: nil, config: .emptyAvailable)
    XCTAssertTrue(candCat.full.userRolesIncomplete)
    XCTAssertEqual(candCat.full.roles.count, HarnessFileConfinement.Limits.maxLayerCandidates)
    XCTAssertEqual(candCat.full.roles.last?.name, "r0511", "辞書順先頭 512 件を保持")
    XCTAssertTrue(
      candCat.full.layerDiagnostics.contains { $0.diagnostic.code == .entryLimitExceeded })

    let userRaw = base.appendingPathComponent("raw", isDirectory: true)
    let rolesRaw = userRaw.appendingPathComponent("roles", isDirectory: true)
    try FileManager.default.createDirectory(at: rolesRaw, withIntermediateDirectories: true)
    for idx in 0..<(HarnessFileConfinement.Limits.maxLayerRawEntries + 1) {
      FileManager.default.createFile(
        atPath: rolesRaw.appendingPathComponent(".h\(idx)").path, contents: Data())
    }
    let rawCat = HarnessCatalogLoader.load(
      userRoot: userRaw, repositoryPath: nil, workspaceId: nil, config: .emptyAvailable)
    XCTAssertTrue(rawCat.full.userRolesIncomplete)
    XCTAssertTrue(
      rawCat.full.layerDiagnostics.contains { $0.diagnostic.code == .entryLimitExceeded })
  }

  /// 実 `HarnessConfigStore` との E2E: 未信頼（ユーザー保護）→ プレビューダイジェスト信頼 →
  /// 付属ファイル 1 バイト改変で `.digestChanged`・ユーザー復帰（旧信頼記録は自動削除されない）。
  @MainActor
  func testEndToEndTrustGrantAndTamperDetectionPreservesSavedRecord() throws {
    let base = TestScratch.caseDir.appendingPathComponent("e2e", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repoRoot = base.appendingPathComponent("repo", isDirectory: true)
    try writeSkill(at: userRoot.appendingPathComponent("skills/deploy"), name: "deploy", body: "u")
    let repoSkill = repoRoot.appendingPathComponent(".orbe/skills/deploy", isDirectory: true)
    try writeSkill(at: repoSkill, name: "deploy", body: "r")
    let helper = repoSkill.appendingPathComponent("script.sh")
    try Data("echo ok\n".utf8).write(to: helper)

    let store = HarnessConfigStore.open()
    defer { store.close() }

    let first = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, configStore: store)
    XCTAssertEqual(first.runtime.skillsByName["deploy"]?.source, .user)
    let preview = try XCTUnwrap(
      first.full.skills.first { $0.identity == .init(name: "deploy", source: .repository) })
    let digest = try XCTUnwrap(preview.digestSHA256)
    let scope = try XCTUnwrap(first.full.repositoryTarget?.scope)
    XCTAssertEqual(preview.overrideStatus, .overrideCandidate)

    try store.setTrust(scope: scope, kind: .skill, name: "deploy", digestSHA256: digest)
    let trusted = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, configStore: store)
    XCTAssertEqual(trusted.runtime.skillsByName["deploy"]?.source, .repository)
    XCTAssertEqual(trusted.runtime.skillsByName["deploy"]?.overridesUser, true)

    try Data("echo OK\n".utf8).write(to: helper)
    let tampered = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, configStore: store)
    XCTAssertEqual(tampered.runtime.skillsByName["deploy"]?.source, .user, "改変でユーザー層復帰")
    let tamperedRepo = tampered.full.skills.first {
      $0.identity == .init(name: "deploy", source: .repository)
    }
    XCTAssertEqual(tamperedRepo?.untrustedReason, .digestChanged)
    XCTAssertEqual(
      store.trustedDigest(scope: scope, kind: .skill, name: "deploy"), digest,
      "読込で旧信頼記録を自動削除しない")
  }

  /// `userRoot` が非 `file://`・相対 `file:`・NUL 含有 URL のときユーザー層のみ不完全扱いとし、
  /// リポジトリ層の有効スキルは隔離維持する（`/` 直後の結合文字を含む絶対 `file://` URL は受理）。
  @MainActor
  func testInvalidUserRootFailsClosedWithoutDisruptingRepositoryLayer() throws {
    let base = TestScratch.caseDir.appendingPathComponent("bad-user-root", isDirectory: true)
    let repoRoot = base.appendingPathComponent("repo", isDirectory: true)
    try writeSkill(at: repoRoot.appendingPathComponent(".orbe/skills/keep"), name: "keep")

    let store = HarnessConfigStore.open()
    defer { store.close() }
    let seed = HarnessCatalogLoader.load(
      userRoot: base.appendingPathComponent("missing-home", isDirectory: true),
      repositoryPath: repoRoot.path,
      workspaceId: nil,
      configStore: store)
    let repoSkill = try XCTUnwrap(seed.full.skills.first)
    let scope = try XCTUnwrap(seed.full.repositoryTarget?.scope)
    try store.setTrust(
      scope: scope, kind: .skill, name: "keep", digestSHA256: try XCTUnwrap(repoSkill.digestSHA256))

    let invalidRoots: [(String, URL)] = [
      ("https", try XCTUnwrap(URL(string: "https://example.com/home"))),
      ("relative-file", try XCTUnwrap(URL(string: "file:relative/home"))),
      ("empty-file", try XCTUnwrap(URL(string: "file:"))),
    ]
    for (label, badRoot) in invalidRoots {
      let catalog = HarnessCatalogLoader.load(
        userRoot: badRoot, repositoryPath: repoRoot.path, workspaceId: nil, configStore: store)
      XCTAssertTrue(catalog.full.userSkillsIncomplete, "\(label): user skills incomplete")
      XCTAssertTrue(catalog.full.userRolesIncomplete, "\(label): user roles incomplete")
      XCTAssertTrue(
        catalog.full.layerDiagnostics.contains {
          $0.source == .user && $0.kind == .root && $0.diagnostic.code == .unreadable
        },
        "\(label): root diagnostic")
      XCTAssertEqual(catalog.runtime.skills.map(\.name), ["keep"], "\(label): リポジトリ層は維持")
      XCTAssertTrue(
        catalog.runtime.skillsByName["keep"]?.definition.directory.hasPrefix("/") == true)
    }

    let combiningRoot = try XCTUnwrap(URL(string: "file:///%CC%81"))
    XCTAssertTrue(
      HarnessInstructionText.isValidUserRoot(combiningRoot),
      "先頭 / 判定は UTF-8 バイト基準で結合文字融合の影響を受けない")
  }

  /// NUL バイトを含む `file://` URL を `userRoot` に渡したとき、ユーザー層を不完全扱いへ倒す。
  func testUserRootWithNulByteFailsClosed() throws {
    let fromPath = URL(fileURLWithPath: "/tmp/orbe-user\0root")
    let fromString = try XCTUnwrap(URL(string: "file:///tmp/orbe-user%00root"))
    XCTExpectFailure(
      "URL.path が %00 を復号せずリテラル保持するため isValidUserRoot の NUL 検査をすり抜ける"
    ) {
      XCTAssertFalse(HarnessInstructionText.isValidUserRoot(fromPath))
      XCTAssertFalse(HarnessInstructionText.isValidUserRoot(fromString))
      let catalog = HarnessCatalogLoader.load(
        userRoot: fromPath, repositoryPath: nil, workspaceId: nil, config: .emptyAvailable)
      XCTAssertTrue(catalog.full.userSkillsIncomplete)
      XCTAssertTrue(catalog.full.userRolesIncomplete)
    }
  }

  private func writeSkill(at dir: URL, name: String, body: String = "body") throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data("---\nname: \(name)\ndescription: desc\n---\n\(body)\n".utf8)
      .write(to: dir.appendingPathComponent("SKILL.md"))
  }

  private func writeRole(at file: URL, description: String) throws {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("---\ndescription: \(description)\n---\n".utf8).write(to: file)
  }
}
