import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `loadSkills` / `loadRoles` の I/O 省略（`runtimeOnly` およびユーザー層不正名・予約名 `model`）、
/// 層サイズ上限の不完全フラグ分離・`load`/`loadRuntime` および `preview`/`composeForRuntime` 一致、
/// 最終候補の単一上限超過境界を守る。
extension HarnessCatalogLoaderTests {
  /// 実行時専用経路は未信頼・DB 不可・不正名（予約名 `model` 含む）リポジトリ候補を読まず `skippedNames` へ回し、
  /// ユーザー層の不正名・予約名候補は全件／実行時とも本文 I/O せず名前診断のみで確定する。
  func testLoadEntriesSkipsIOForRuntimeRepoAndUserInvalidNames() throws {
    let base = TestScratch.caseDir.appendingPathComponent("io-skip", isDirectory: true)
    let scope = try XCTUnwrap(HarnessRepositoryScope.directory(base.path))
    let dummyDigest = String(repeating: "a", count: 64)
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    try assertRepositorySkillAndRoleRuntimeSkip(
      base: base, scope: scope, digest: dummyDigest, trustedAt: now)
    try assertUserInvalidNameSkipsIO(base: base)
  }

  private func assertRepositorySkillAndRoleRuntimeSkip(
    base: URL, scope: HarnessRepositoryScope, digest: String, trustedAt: Date
  ) throws {
    let repoSkills = base.appendingPathComponent("repo-skills", isDirectory: true)
    let repoRoles = base.appendingPathComponent("repo-roles", isDirectory: true)
    for name in ["trusted-ok", "untrusted", "Bad", "model"] {
      try FileManager.default.createDirectory(
        at: repoSkills.appendingPathComponent(name, isDirectory: true),
        withIntermediateDirectories: true)
    }
    try writeSkill(at: repoSkills.appendingPathComponent("trusted-ok"), name: "trusted-ok")
    try writeRole(at: repoRoles.appendingPathComponent("trusted-ok.md"), description: "ok")
    for name in ["untrusted.md", "Bad.md"] {
      try FileManager.default.createDirectory(
        at: repoRoles.appendingPathComponent(name, isDirectory: true),
        withIntermediateDirectories: true)
    }

    let skillFd = openContainerFd(repoSkills)
    defer { close(skillFd) }
    let roleFd = openContainerFd(repoRoles)
    defer { close(roleFd) }

    // 仮に不正名・予約名の信頼記録が存在しても、名前規約違反なら未信頼扱いとして読込を省略する。
    let trustEntries: [(HarnessTrustTargetKind, String)] = [
      (.skill, "trusted-ok"), (.skill, "Bad"), (.skill, "model"),
      (.role, "trusted-ok"), (.role, "Bad"),
    ]
    let records = Dictionary(
      uniqueKeysWithValues: trustEntries.map { kind, name in
        let rec = HarnessTrustRecord(
          scope: scope, kind: kind, name: name, digestSHA256: digest, trustedAt: trustedAt)
        return (rec.key, rec)
      })
    let mixedConfig = HarnessConfigSnapshot(
      isAvailable: true, unavailableReason: nil, trustRecords: records,
      globalRoleAssignments: [:], workspaceRoleAssignments: [:])

    let mixedSkills = HarnessCatalogLoader.loadSkills(
      .init(
        dirFd: skillFd, containerPath: repoSkills.path, source: .repository, kind: .skills,
        scope: scope, config: mixedConfig, runtimeOnly: true))
    XCTAssertEqual(mixedSkills.entries.map(\.name), ["trusted-ok"])
    XCTAssertEqual(mixedSkills.skippedNames, ["untrusted", "Bad", "model"])

    let mixedRoles = HarnessCatalogLoader.loadRoles(
      .init(
        dirFd: roleFd, containerPath: repoRoles.path, source: .repository, kind: .roles,
        scope: scope, config: mixedConfig, runtimeOnly: true))
    XCTAssertEqual(mixedRoles.entries.map(\.name), ["trusted-ok"])
    XCTAssertEqual(mixedRoles.skippedNames, ["untrusted", "Bad"])

    for cfg in [HarnessConfigSnapshot.emptyAvailable, .unavailable(reason: "locked")] {
      let emptySkills = HarnessCatalogLoader.loadSkills(
        .init(
          dirFd: skillFd, containerPath: repoSkills.path, source: .repository, kind: .skills,
          scope: scope, config: cfg, runtimeOnly: true))
      XCTAssertTrue(emptySkills.entries.isEmpty)
      XCTAssertEqual(emptySkills.skippedNames, ["trusted-ok", "untrusted", "Bad", "model"])

      let emptyRoles = HarnessCatalogLoader.loadRoles(
        .init(
          dirFd: roleFd, containerPath: repoRoles.path, source: .repository, kind: .roles,
          scope: scope, config: cfg, runtimeOnly: true))
      XCTAssertTrue(emptyRoles.entries.isEmpty)
      XCTAssertEqual(emptyRoles.skippedNames, ["trusted-ok", "untrusted", "Bad"])
    }
  }

  private func assertUserInvalidNameSkipsIO(base: URL) throws {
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

  /// リポジトリ役割の層サイズ上限超過（未信頼超過・DB 不可時超過・信頼済み途中超過）で
  /// `load().runtime == loadRuntime().runtime`、`preview == composeForRuntime`、
  /// 解決・未知参照・混合循環・未読込残余の保留理由と `full` 一覧非漏出を守る。
  @MainActor
  func testLoadPrioritizesTrustedRepositoryRolesBeforeLayerSizeBudget() throws {
    let base = TestScratch.caseDir.appendingPathComponent("role-budget", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repoRoot = base.appendingPathComponent("repo", isDirectory: true)
    let roles = repoRoot.appendingPathComponent(".orbe/roles", isDirectory: true)

    try writeRole(at: userRoot.appendingPathComponent("roles/u-only.md"), description: "user-only")
    try writeRole(
      at: userRoot.appendingPathComponent("roles/u-cycle.md"), description: "uc",
      yamlExtra: "allowed-roles: [r-mix]\n")
    try writeRole(
      at: userRoot.appendingPathComponent("roles/u-ref-skipped.md"), description: "urs",
      yamlExtra: "allowed-roles: [zzz-untrusted-tail]\n")

    try writeRole(
      at: roles.appendingPathComponent("zzz-trusted.md"), description: "keep",
      yamlExtra: "allowed-roles: [u-only, zzz-untrusted-tail]\n")
    try writeRole(
      at: roles.appendingPathComponent("r-mix.md"), description: "rm",
      yamlExtra: "allowed-roles: [u-cycle]\n")
    try writeRole(
      at: roles.appendingPathComponent("a-00-unknown.md"), description: "unk",
      yamlExtra: "allowed-roles: [no-such-role]\n")
    try writeRole(at: roles.appendingPathComponent("zzz-untrusted-tail.md"), description: "tail")

    let store = HarnessConfigStore.open()
    defer { store.close() }
    let seed = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, configStore: store)
    let scope = try XCTUnwrap(seed.full.repositoryTarget?.scope)
    for name in ["zzz-trusted", "r-mix"] {
      let digest = try XCTUnwrap(seed.full.roles.first { $0.name == name }?.digestSHA256)
      try store.setTrust(scope: scope, kind: .role, name: name, digestSHA256: digest)
    }

    let padBytes =
      Data("---\ndescription: pad\n---\n".utf8) + Data(repeating: 0x61, count: 1_000_000)
    try writeHardlinkedCopies(
      in: roles, prefix: "a-pad-", count: 17, data: padBytes)

    try assertUntrustedRoleBudgetTruncation(
      userRoot: userRoot, repoRoot: repoRoot, config: store.snapshot())
    try assertUnavailableRoleBudgetTruncation(userRoot: userRoot, repoRoot: repoRoot)
    try assertTrustedMidBudgetTruncation(
      userRoot: userRoot, repoRoot: repoRoot, scope: scope, store: store)
  }

  @MainActor
  private func assertUntrustedRoleBudgetTruncation(
    userRoot: URL, repoRoot: URL, config: HarnessConfigSnapshot
  ) throws {
    let full = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, config: config)
    let rt = HarnessCatalogLoader.loadRuntime(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, config: config)

    XCTAssertFalse(full.full.repositoryRolesIncomplete)
    XCTAssertTrue(full.full.repositoryRolesContentIncomplete)
    XCTAssertTrue(
      full.full.layerDiagnostics.contains { $0.diagnostic.code == .layerSizeLimitExceeded })
    XCTAssertEqual(full.runtime, rt.runtime)
    XCTAssertFalse(
      full.full.roles.contains { $0.name == "zzz-untrusted-tail" },
      "未読込残余候補が full.roles へ漏出しない")

    let trusted = try XCTUnwrap(full.runtime.rolesByName["zzz-trusted"])
    XCTAssertEqual(trusted.resolvedRoles, [.init(name: "u-only", source: .user)])
    XCTAssertEqual(
      trusted.heldRoles, [.init(name: "zzz-untrusted-tail", reason: .untrustedRepositoryEntry)])
    let fullTrusted = try XCTUnwrap(
      full.full.roles.first { $0.identity == .init(name: "zzz-trusted", source: .repository) })
    XCTAssertEqual(
      fullTrusted.heldRoles, [.init(name: "zzz-untrusted-tail", reason: .untrustedRepositoryEntry)])
    let fullUserRef = try XCTUnwrap(
      full.full.roles.first { $0.identity == .init(name: "u-ref-skipped", source: .user) })
    XCTAssertEqual(
      fullUserRef.heldRoles, [.init(name: "zzz-untrusted-tail", reason: .untrustedRepositoryEntry)])

    let unknown = try XCTUnwrap(full.full.roles.first { $0.name == "a-00-unknown" })
    XCTAssertEqual(unknown.validity, .invalid)
    XCTAssertFalse(unknown.canTrust)
    XCTAssertEqual(unknown.diagnostics.map(\.code), [.unknownRoleReference("no-such-role")])

    let mixRepo = try XCTUnwrap(full.full.roles.first { $0.name == "r-mix" })
    XCTAssertEqual(mixRepo.validity, .invalid)
    XCTAssertEqual(mixRepo.diagnostics.first?.code, .roleCycle(["r-mix", "u-cycle", "r-mix"]))
    XCTAssertNotNil(full.runtime.rolesByName["u-cycle"], "混合循環のユーザー層側は保護される")

    let rootPreview = HarnessPromptComposer.preview(
      kind: .claude, target: .root, tabCwd: repoRoot.path, workspaceRootPath: repoRoot.path,
      workspaceId: nil, userRoot: userRoot, config: config)
    let rootCompose = HarnessPromptComposer.composeForRuntime(
      kind: .claude, role: nil, tabCwd: repoRoot.path, workspaceRootPath: repoRoot.path,
      workspaceId: nil, userRoot: userRoot, config: config)
    XCTAssertEqual(rootPreview, rootCompose)

    let childPreview = HarnessPromptComposer.preview(
      kind: .claude, target: .role(trusted.identity), tabCwd: repoRoot.path,
      workspaceRootPath: repoRoot.path, workspaceId: nil, userRoot: userRoot, config: config)
    let childCompose = HarnessPromptComposer.composeForRuntime(
      kind: .claude, role: trusted.definition, tabCwd: repoRoot.path,
      workspaceRootPath: repoRoot.path, workspaceId: nil, userRoot: userRoot, config: config)
    XCTAssertEqual(childPreview, childCompose)
  }

  private func assertUnavailableRoleBudgetTruncation(userRoot: URL, repoRoot: URL) throws {
    let unavailable = HarnessConfigSnapshot.unavailable(reason: "locked")
    let full = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, config: unavailable)
    let rt = HarnessCatalogLoader.loadRuntime(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, config: unavailable)

    XCTAssertFalse(full.full.repositoryRolesIncomplete)
    XCTAssertTrue(full.full.repositoryRolesContentIncomplete)
    XCTAssertEqual(full.runtime, rt.runtime)
    XCTAssertFalse(full.full.roles.contains { $0.name == "zzz-untrusted-tail" })
    let userRef = try XCTUnwrap(
      full.full.roles.first { $0.identity == .init(name: "u-ref-skipped", source: .user) })
    XCTAssertEqual(
      userRef.heldRoles, [.init(name: "zzz-untrusted-tail", reason: .untrustedRepositoryEntry)])
    if case .unavailable(let reason) = full.runtime.resolveRoleForResume(
      .init(name: "zzz-untrusted-tail", source: .repository), callerRole: nil)
    {
      XCTAssertEqual(
        reason,
        "リポジトリ層の役割「zzz-untrusted-tail」は設定データベースが利用不可のため未信頼扱いです。")
    } else {
      XCTFail("DB 不可時の未読込残余は unavailable")
    }
  }

  @MainActor
  private func assertTrustedMidBudgetTruncation(
    userRoot: URL, repoRoot: URL, scope: HarnessRepositoryScope, store: HarnessConfigStore
  ) throws {
    let roles = repoRoot.appendingPathComponent(".orbe/roles", isDirectory: true)
    let rolesFd = openContainerFd(roles)
    defer { close(rolesFd) }
    let padDigest = try HarnessFileConfinement.readRepositoryRole(
      rolesDirFd: rolesFd, fileName: "a-pad-00.md"
    ).digestSHA256
    for idx in 0..<17 {
      try store.setTrust(
        scope: scope, kind: .role, name: String(format: "a-pad-%02d", idx),
        digestSHA256: padDigest)
    }

    let snap = store.snapshot()
    let full = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, config: snap)
    let rt = HarnessCatalogLoader.loadRuntime(
      userRoot: userRoot, repositoryPath: repoRoot.path, workspaceId: nil, config: snap)
    XCTAssertEqual(full.runtime, rt.runtime, "信頼済み途中超過でも orderedCandidates 共通化で一致")
    // 辞書順で a-pad-00 より前の未信頼候補 a-00-unknown も skipped に入らず不完全理由で一致する。
    if case .unavailable(let reason) = rt.runtime.resolveRoleForResume(
      .init(name: "a-00-unknown", source: .repository), callerRole: nil)
    {
      XCTAssertEqual(
        reason,
        "リポジトリ層の役割「a-00-unknown」はリポジトリ層の読み込みが不完全なため利用できません。")
    } else {
      XCTFail("信頼済み途中超過時は読み込み不完全理由を返す")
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

  /// 最終候補が単一上限超過と同時に残予算を負にした場合（未処理候補 0 件）は
  /// 層サイズ上限超過を立てず、後続候補が存在する場合のみ打ち切る。
  func testFinalRoleSingleFileOverflowWithNegativeBudgetDoesNotSetLayerSizeLimit() throws {
    let base = TestScratch.caseDir.appendingPathComponent("final-overflow", isDirectory: true)
    let roles = base.appendingPathComponent("roles", isDirectory: true)
    let header = Data("---\ndescription: p\n---\n".utf8)
    let exactOneMiB =
      header
      + Data(repeating: 0x63, count: HarnessFileConfinement.Limits.maxMarkdownBytes - header.count)
    try writeHardlinkedCopies(in: roles, prefix: "a-pad-", count: 15, data: exactOneMiB)
    try Data(repeating: 0x64, count: HarnessFileConfinement.Limits.maxMarkdownBytes + 1)
      .write(to: roles.appendingPathComponent("z-over.md"))

    let dirFd = openContainerFd(roles)
    defer { close(dirFd) }
    let ctx = HarnessCatalogLoader.ContainerLoadContext(
      dirFd: dirFd, containerPath: roles.path, source: .user, kind: .roles,
      scope: nil, config: .emptyAvailable, runtimeOnly: false)

    let withoutNext = HarnessCatalogLoader.loadRoles(ctx)
    XCTAssertFalse(withoutNext.incomplete, "未処理候補 0 件なら incomplete を立てない")
    XCTAssertFalse(withoutNext.contentIncomplete)
    XCTAssertEqual(withoutNext.diagnostics, [])
    let overEntry = try XCTUnwrap(withoutNext.entries.first { $0.name == "z-over" })
    XCTAssertEqual(overEntry.diagnostics.map(\.code), [.fileTooLarge])

    try writeRole(at: roles.appendingPathComponent("zz-after.md"), description: "next")
    let withNext = HarnessCatalogLoader.loadRoles(ctx)
    XCTAssertTrue(withNext.incomplete, "後続候補があれば残予算負で打ち切る")
    XCTAssertTrue(withNext.contentIncomplete)
    XCTAssertEqual(withNext.diagnostics.map(\.diagnostic.code), [.layerSizeLimitExceeded])
    XCTAssertFalse(withNext.entries.contains { $0.name == "zz-after" })
  }

  private func openContainerFd(_ url: URL) -> Int32 {
    let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    XCTAssertGreaterThanOrEqual(fd, 0)
    return fd
  }

  private func writeHardlinkedCopies(
    in dir: URL, prefix: String, count: Int, data: Data
  ) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let first = dir.appendingPathComponent(String(format: "\(prefix)%02d.md", 0))
    try data.write(to: first)
    for idx in 1..<count {
      let next = dir.appendingPathComponent(String(format: "\(prefix)%02d.md", idx))
      XCTAssertEqual(Darwin.link(first.path, next.path), 0)
    }
  }
}
