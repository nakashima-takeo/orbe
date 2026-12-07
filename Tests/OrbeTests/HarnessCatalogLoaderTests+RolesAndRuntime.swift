import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `userRoot` URL 検証、リポジトリ層役割ライフサイクル、`.orbe/skills/` 通常ファイル遮蔽、
/// 実行時専用経路 `loadRuntime`・信頼済み先行読込・層バイト上限・`HarnessLiveContextProvider` を守る。
extension HarnessCatalogLoaderTests {
  /// `validatedUserRootPath` が `%2F`・不正 UTF-8 `%FF`・非ローカルホスト・付帯 URL 要素を拒否し、
  /// `localhost`・リテラル `%2500` / `%252F`・末尾 `/` 除去を受理する。
  func testValidatedUserRootPathRejectsUnsafeComponentsAndPreservesLiteralPercents() throws {
    let rejected = [
      "file:///tmp/a%2Fb",
      "file:///tmp/a%2fb",
      "file:///tmp/a%FFb",
      "file://other.example/tmp/u",
      "file://%6cocalhost/tmp/u",
      "file://user@localhost/tmp/u",
      "file://user:pass@localhost/tmp/u",
      "file://localhost:8080/tmp/u",
      "file:///tmp/u?a=1",
      "file:///tmp/u?",
      "file:///tmp/u#frag",
      "file:///tmp/u#",
    ]
    for raw in rejected {
      let url = try XCTUnwrap(URL(string: raw, encodingInvalidCharacters: false), raw)
      XCTAssertNil(HarnessCatalogLoader.validatedUserRootPath(url), "拒否されるべき: \(raw)")
    }

    let accepted: [(String, String)] = [
      ("file:///", "/"),
      ("file:///tmp/u///", "/tmp/u"),
      ("file://localhost/tmp/u", "/tmp/u"),
      ("file://LOCALHOST/tmp/u/", "/tmp/u"),
      ("file:///tmp/%2500", "/tmp/%00"),
      ("file:///tmp/%252F", "/tmp/%2F"),
    ]
    for (raw, expected) in accepted {
      let url = try XCTUnwrap(URL(string: raw, encodingInvalidCharacters: false), raw)
      XCTAssertEqual(HarnessCatalogLoader.validatedUserRootPath(url), expected, raw)
    }
  }

  /// リポジトリ層役割の読込・相対 symlink・信頼付与・1 バイト改変検知・BOM 名隔離・
  /// `.orbe` symlink 診断を守る。
  @MainActor
  func testRepositoryRoleLifecycleSymlinksIsolationAndOrbeSymlink() throws {
    let base = TestScratch.caseDir.appendingPathComponent("repo-role-e2e", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repoRoot = base.appendingPathComponent("repo", isDirectory: true)
    let rolesDir = repoRoot.appendingPathComponent(".orbe/roles", isDirectory: true)
    let outside = base.appendingPathComponent("outside.md")
    try writeRole(at: outside, description: "secret")
    try writeRole(at: userRoot.appendingPathComponent("roles/worker.md"), description: "user")
    let repoWorker = rolesDir.appendingPathComponent("worker.md")
    try writeRole(at: repoWorker, description: "repo-v1")
    try writeRole(at: rolesDir.appendingPathComponent("sub/real.md"), description: "nested")
    try writeRole(at: rolesDir.appendingPathComponent("\u{FEFF}worker.md"), description: "bom")
    try FileManager.default.createSymbolicLink(
      atPath: rolesDir.appendingPathComponent("alias.md").path, withDestinationPath: "sub/real.md")
    try FileManager.default.createSymbolicLink(
      atPath: rolesDir.appendingPathComponent("escape.md").path,
      withDestinationPath: "../../../outside.md")
    try FileManager.default.createDirectory(
      at: rolesDir.appendingPathComponent("dir-role.md"), withIntermediateDirectories: true)

    let store = HarnessConfigStore.open()
    defer { store.close() }

    let initial = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, configStore: store)
    let repoRoles = Dictionary(
      uniqueKeysWithValues: initial.full.roles
        .filter { $0.source == .repository }
        .map { ($0.name, $0) })
    XCTAssertEqual(repoRoles["worker"]?.validity, .valid)
    XCTAssertEqual(repoRoles["alias"]?.validity, .valid)
    XCTAssertNotNil(repoRoles["alias"]?.digestSHA256)
    XCTAssertEqual(repoRoles["escape"]?.diagnostics.first?.code, .symlinkEscape)
    XCTAssertEqual(repoRoles["dir-role"]?.diagnostics.first?.code, .notARegularFile)
    XCTAssertEqual(
      repoRoles["\u{FEFF}worker"]?.diagnostics.first?.code, .invalidRoleName("\u{FEFF}worker"))
    XCTAssertEqual(initial.runtime.rolesByName["worker"]?.source, .user)

    let digest = try XCTUnwrap(repoRoles["worker"]?.digestSHA256)
    let scope = try XCTUnwrap(initial.full.repositoryTarget?.scope)
    try store.setTrust(scope: scope, kind: .role, name: "worker", digestSHA256: digest)
    let trusted = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, configStore: store)
    XCTAssertEqual(trusted.runtime.rolesByName["worker"]?.source, .repository)
    XCTAssertEqual(trusted.runtime.rolesByName["worker"]?.overridesUser, true)

    try writeRole(at: repoWorker, description: "repo-v2")
    let tampered = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, configStore: store)
    XCTAssertEqual(tampered.runtime.rolesByName["worker"]?.source, .user)
    let tamperedEntry = tampered.full.roles.first {
      $0.identity == .init(name: "worker", source: .repository)
    }
    XCTAssertEqual(tamperedEntry?.untrustedReason, .digestChanged)
    XCTAssertEqual(store.trustedDigest(scope: scope, kind: .role, name: "worker"), digest)

    try assertOrbeRootSymlinkDiagnostic(base: base, userRoot: userRoot)
  }

  private func assertOrbeRootSymlinkDiagnostic(base: URL, userRoot: URL) throws {
    let outsideOrbe = base.appendingPathComponent("ext-orbe", isDirectory: true)
    let symRepo = base.appendingPathComponent("sym-orbe-repo", isDirectory: true)
    try FileManager.default.createDirectory(at: outsideOrbe, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: symRepo, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: symRepo.appendingPathComponent(".orbe").path, withDestinationPath: outsideOrbe.path)
    let catalog = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: symRepo.path, workspaceId: nil, config: .emptyAvailable)
    XCTAssertTrue(catalog.full.repositorySkillsIncomplete)
    XCTAssertTrue(catalog.full.repositoryRolesIncomplete)
    XCTAssertTrue(
      catalog.full.layerDiagnostics.contains {
        $0.source == .repository && $0.kind == .root && $0.diagnostic.code == .symlinkRejected
      })
  }

  /// `.orbe/skills/` 直下の有効スキル名通常ファイルは `.notADirectory` として遮蔽し、
  /// 非スキル名およびユーザー層通常ファイルは無視する。
  @MainActor
  func testRepositorySkillRegularFileShadowsValidSkillNameOnly() throws {
    let base = TestScratch.caseDir.appendingPathComponent("skill-regfile", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repoRoot = base.appendingPathComponent("repo", isDirectory: true)
    let repoSkills = repoRoot.appendingPathComponent(".orbe/skills", isDirectory: true)
    try FileManager.default.createDirectory(at: repoSkills, withIntermediateDirectories: true)
    try writeSkill(at: userRoot.appendingPathComponent("skills/deploy"), name: "deploy")
    try Data("ignored".utf8).write(to: userRoot.appendingPathComponent("skills/plain"))
    try Data("replaced".utf8).write(to: repoSkills.appendingPathComponent("deploy"))
    try Data("readme".utf8).write(to: repoSkills.appendingPathComponent("README.md"))
    try writeRole(
      at: repoRoot.appendingPathComponent(".orbe/roles/lead.md"),
      description: "lead", yamlExtra: "allowed-skills: [deploy]\n")

    let store = HarnessConfigStore.open()
    defer { store.close() }
    let seed = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, configStore: store)
    let scope = try XCTUnwrap(seed.full.repositoryTarget?.scope)
    let leadDigest = try XCTUnwrap(seed.full.roles.first { $0.name == "lead" }?.digestSHA256)
    try store.setTrust(scope: scope, kind: .role, name: "lead", digestSHA256: leadDigest)

    let untrusted = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, configStore: store)
    XCTAssertEqual(untrusted.full.skills.map(\.name), ["deploy", "deploy"])
    let repoDeploy = try XCTUnwrap(untrusted.full.skills.first { $0.source == .repository })
    XCTAssertEqual(repoDeploy.diagnostics.first?.code, .notADirectory)
    XCTAssertEqual(repoDeploy.untrustedReason, .digestUnavailable)
    XCTAssertEqual(untrusted.full.untrustedSkillCount, 0)
    XCTAssertEqual(untrusted.full.invalidSkillCount, 1)
    XCTAssertEqual(
      untrusted.runtime.rolesByName["lead"]?.heldSkills,
      [.init(name: "deploy", reason: .untrustedRepositoryEntry)],
      "通常ファイル置換でもユーザー層へ無警告フォールバックしない")

    try store.setTrust(
      scope: scope, kind: .skill, name: "deploy", digestSHA256: String(repeating: "a", count: 64))
    let full = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, configStore: store)
    let rt = HarnessCatalogLoader.loadRuntime(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, config: store.snapshot())
    XCTAssertEqual(
      full.runtime.rolesByName["lead"]?.heldSkills,
      [.init(name: "deploy", reason: .invalidRepositoryEntry)])
    XCTAssertEqual(full.runtime, rt.runtime)
  }

  /// `loadRuntime` は未信頼・DB 不可・不正名リポジトリ候補を開かず、`load().runtime` と理由が一致する。
  @MainActor
  func testLoadRuntimeSkipsUntrustedCandidatesAndMatchesFullRuntimeReasons() throws {
    let base = TestScratch.caseDir.appendingPathComponent("runtime-skip", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repoRoot = base.appendingPathComponent("repo", isDirectory: true)
    let fifoSkill = repoRoot.appendingPathComponent(".orbe/skills/fifo-skill", isDirectory: true)
    let repoRoles = repoRoot.appendingPathComponent(".orbe/roles", isDirectory: true)
    try FileManager.default.createDirectory(at: fifoSkill, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: repoRoles, withIntermediateDirectories: true)
    XCTAssertEqual(mkfifo(fifoSkill.appendingPathComponent("SKILL.md").path, 0o600), 0)
    XCTAssertEqual(mkfifo(repoRoles.appendingPathComponent("fifo-role.md").path, 0o600), 0)
    XCTAssertEqual(mkfifo(repoRoles.appendingPathComponent("Bad.md").path, 0o600), 0)
    try writeRole(
      at: userRoot.appendingPathComponent("roles/caller.md"),
      description: "caller",
      yamlExtra: "allowed-skills: [fifo-skill]\nallowed-roles: [fifo-role]\n")

    for cfg in [HarnessConfigSnapshot.emptyAvailable, .unavailable(reason: "locked")] {
      let rt = HarnessCatalogLoader.loadRuntime(
        userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, config: cfg
      ).runtime
      let caller = try XCTUnwrap(rt.rolesByName["caller"])
      XCTAssertEqual(
        caller.heldSkills, [.init(name: "fifo-skill", reason: .untrustedRepositoryEntry)])
      XCTAssertEqual(
        caller.heldRoles, [.init(name: "fifo-role", reason: .untrustedRepositoryEntry)])
    }

    try assertFullAndRuntimeReasonsMatch(base: base)
  }

  @MainActor
  private func assertFullAndRuntimeReasonsMatch(base: URL) throws {
    let userRoot = base.appendingPathComponent("parity-home", isDirectory: true)
    let repoRoot = base.appendingPathComponent("parity-repo", isDirectory: true)
    let roles = repoRoot.appendingPathComponent(".orbe/roles", isDirectory: true)
    try writeRole(at: roles.appendingPathComponent("new-ok.md"), description: "ok")
    try Data("broken".utf8).write(to: roles.appendingPathComponent("new-bad.md"))
    try writeRole(at: roles.appendingPathComponent("chg-ok.md"), description: "v1")
    try Data("broken-v2".utf8).write(to: roles.appendingPathComponent("chg-bad.md"))
    try Data("bad-same".utf8).write(to: roles.appendingPathComponent("trust-bad.md"))
    try FileManager.default.createDirectory(
      at: roles.appendingPathComponent("trust-dir.md"), withIntermediateDirectories: true)
    try writeRole(
      at: userRoot.appendingPathComponent("roles/u.md"), description: "u",
      yamlExtra:
        "allowed-roles: [new-ok, new-bad, chg-ok, chg-bad, trust-bad, trust-dir]\n")

    let store = HarnessConfigStore.open()
    defer { store.close() }
    let seed = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, configStore: store)
    let scope = try XCTUnwrap(seed.full.repositoryTarget?.scope)
    let badDigest = try XCTUnwrap(seed.full.roles.first { $0.name == "trust-bad" }?.digestSHA256)
    let dummy = String(repeating: "f", count: 64)
    try store.setTrust(scope: scope, kind: .role, name: "chg-ok", digestSHA256: dummy)
    try store.setTrust(scope: scope, kind: .role, name: "chg-bad", digestSHA256: dummy)
    try store.setTrust(scope: scope, kind: .role, name: "trust-bad", digestSHA256: badDigest)
    try store.setTrust(scope: scope, kind: .role, name: "trust-dir", digestSHA256: dummy)

    for cfg in [store.snapshot(), .unavailable(reason: "down")] {
      let full = HarnessCatalogLoader.load(
        userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, config: cfg)
      let rt = HarnessCatalogLoader.loadRuntime(
        userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, config: cfg)
      XCTAssertEqual(full.runtime, rt.runtime, "load().runtime と loadRuntime().runtime が完全一致")
    }
  }

  /// 全件読込のリポジトリ層は信頼済み候補を先行読込し、未信頼大容量候補で層上限超過しても隠蔽しない。
  @MainActor
  func testLoadPrioritizesTrustedRepositoryRolesBeforeLayerSizeBudget() throws {
    let base = TestScratch.caseDir.appendingPathComponent("role-budget", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repoRoot = base.appendingPathComponent("repo", isDirectory: true)
    let roles = repoRoot.appendingPathComponent(".orbe/roles", isDirectory: true)
    let trustedFile = roles.appendingPathComponent("zzz-trusted.md")
    try writeRole(at: trustedFile, description: "keep")

    let store = HarnessConfigStore.open()
    defer { store.close() }
    let seed = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, configStore: store)
    let scope = try XCTUnwrap(seed.full.repositoryTarget?.scope)
    let digest = try XCTUnwrap(seed.full.roles.first?.digestSHA256)
    try store.setTrust(scope: scope, kind: .role, name: "zzz-trusted", digestSHA256: digest)

    let pad = Data("---\ndescription: pad\n---\n".utf8) + Data(repeating: 0x61, count: 1_000_000)
    for idx in 0..<17 {
      let name = String(format: "a-pad-%02d.md", idx)
      try pad.write(to: roles.appendingPathComponent(name))
    }

    let full = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, configStore: store)
    XCTAssertTrue(full.full.repositoryRolesIncomplete)
    XCTAssertTrue(
      full.full.layerDiagnostics.contains { $0.diagnostic.code == .layerSizeLimitExceeded })
    XCTAssertNotNil(full.runtime.rolesByName["zzz-trusted"], "信頼済み役割は隠蔽されない")
    XCTAssertTrue(full.full.roles.contains { $0.name == "zzz-trusted" })

    let rt = HarnessCatalogLoader.loadRuntime(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, config: store.snapshot())
    XCTAssertNotNil(rt.runtime.rolesByName["zzz-trusted"])
  }

  /// `HarnessLiveContextProvider` は親からの不正スキル名を走査前に拒否し、
  /// `withConnectionContext` 内で単一スナップショットを共有する。
  @MainActor
  func testLiveContextProviderSkipsInvalidSkillNameAndSharesConnectionContext() throws {
    let base = TestScratch.caseDir.appendingPathComponent("live-provider", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repoRoot = base.appendingPathComponent("repo", isDirectory: true)
    try FileManager.default.createDirectory(at: repoRoot, withIntermediateDirectories: true)

    var readCount = 0
    var currentGlobal = "v1-note"
    let provider = HarnessLiveContextProvider(
      tabCwd: repoRoot.path,
      workspaceRootPath: repoRoot.path,
      workspaceId: UUID(),
      userRoot: { userRoot },
      configSnapshot: {
        readCount += 1
        return HarnessConfigSnapshot(
          isAvailable: true, unavailableReason: nil, trustRecords: [:],
          globalRoleAssignments: [:], workspaceRoleAssignments: [:],
          instructions: .init(globalInstruction: currentGlobal))
      })

    for invalid in ["Bad", "model", "../x"] {
      if case .unavailable = provider.resolveSkill(name: invalid, callerRole: nil) {
      } else {
        XCTFail("不正スキル名 \(invalid) は拒否されるべき")
      }
    }
    XCTAssertEqual(readCount, 0, "不正スキル名はスナップショット読込前に拒否")

    provider.withConnectionContext {
      let first = provider.composeSystemPrompt(kind: .claude, role: nil)
      currentGlobal = "v2-note"
      let nested = provider.withConnectionContext {
        provider.composeSystemPrompt(kind: .claude, role: nil)
      }
      XCTAssertTrue(first.contains("v1-note"))
      XCTAssertEqual(nested, first, "ネストした withConnectionContext でも同一スナップショットを共有")
    }
    XCTAssertEqual(readCount, 1)

    let after = provider.composeSystemPrompt(kind: .claude, role: nil)
    XCTAssertTrue(after.contains("v2-note"), "スコープ終了後は最新スナップショットを再取得")
    XCTAssertEqual(readCount, 2)
  }
}
