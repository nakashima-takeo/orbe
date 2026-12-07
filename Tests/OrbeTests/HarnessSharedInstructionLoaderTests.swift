import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessRepositoryTarget` 拡張（`effectivePath` / `displayName` / `HarnessGitCommonDir`）と
/// `HarnessSharedInstructionLoader` の 4 段評価順・FD 閉じ込め・BOM/改行・生バイト SHA-256 信頼共有を守る。
///
/// 壊れると何が起きるか: `cli-native` 既定のファイルが勝手に読まれて二重注入・FIFO ブロックが起きる、
/// worktree 外 symlink や 1 MiB 超過ファイルが読み込まれる、BOM/改行改変が見逃される、
/// または linked worktree 間で方針上書き・信頼状態が共有されなくなる。
final class HarnessSharedInstructionLoaderTests: OrbeTestCase {
  /// `effectivePath` の非空不正 `tabCwd` 非フォールバック、`HarnessGitCommonDir` の `.directory` 拒否と
  /// NFC/NFD 生 UTF-8 分離、および `displayName` の各境界（linked worktree / bare / `/.git` / 非 git / `/`）を守る。
  func testEffectivePathDisplayNameAndGitCommonDirRawUtf8Equality() throws {
    XCTAssertEqual(
      HarnessRepositoryTarget.effectivePath(tabCwd: nil, workspaceRootPath: "/ws"), "/ws")
    XCTAssertEqual(
      HarnessRepositoryTarget.effectivePath(tabCwd: "", workspaceRootPath: "/ws"), "/ws")
    for nonEmpty in [" ", "relative/dir", "/tmp/a\0b"] {
      XCTAssertEqual(
        HarnessRepositoryTarget.effectivePath(tabCwd: nonEmpty, workspaceRootPath: "/ws"),
        nonEmpty, "非空 tabCwd は workspaceRootPath へ落とさない")
    }

    let dirScope = try XCTUnwrap(HarnessRepositoryScope.directory("/tmp/plain"))
    XCTAssertNil(HarnessGitCommonDir(scope: dirScope), "directory スコープは拒否")
    XCTAssertNil(HarnessGitCommonDir("/private/tmp/repo/.git"), "非正準パスは拒否")

    let nfc = try XCTUnwrap(HarnessGitCommonDir("/tmp/\u{304C}/.git"))
    let nfd = try XCTUnwrap(HarnessGitCommonDir("/tmp/\u{304B}\u{3099}/.git"))
    XCTAssertNotEqual(nfc, nfd)
    let dict: [HarnessGitCommonDir: String] = [nfc: "nfc", nfd: "nfd"]
    XCTAssertEqual(dict[nfc], "nfc")
    XCTAssertEqual(dict[nfd], "nfd")

    func checkName(
      _ root: String, _ kind: HarnessRepositoryScopeKind, _ path: String, _ expected: String
    ) throws {
      let scope = try XCTUnwrap(HarnessRepositoryScope(kind: kind, path: path))
      XCTAssertEqual(
        HarnessRepositoryTarget(worktreeRoot: root, scope: scope).displayName, expected)
    }
    try checkName("/tmp/wt", .git, "/tmp/app/.git", "app")
    try checkName("/tmp/wt", .git, "/tmp/app.git", "app.git")
    try checkName("/", .git, "/.git", ".git")
    try checkName("/tmp/.git", .directory, "/tmp/.git", ".git")
    try checkName("/", .directory, "/", "/")
    try checkName("/tmp/w", .git, "/tmp/\u{0301}/.git", "\u{0301}")
  }

  /// 4 段評価順（DB 利用不可 → `target == nil` → `orbe-append` 不在 → 読込）と、
  /// `loadForCLI` / `loadAll` の評価スコープ分離および未読込保証（FIFO・壊れ symlink を開かない）を守る。
  func testFourStageEvaluationOrderAndSkipsOpeningWhenNotOrbeAppend() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("eval-order", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let claudeFifo = dir.appendingPathComponent("CLAUDE.md")
    XCTAssertEqual(mkfifo(claudeFifo.path, 0o600), 0)
    try FileManager.default.createSymbolicLink(
      atPath: dir.appendingPathComponent("AGENTS.md").path,
      withDestinationPath: "missing-target.md")
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: dir.path))

    // ① !config.isAvailable は target == nil や汚染 snapshot より優先し、全方針 default・未読込。
    let poisonedState = HarnessConfigInstructionState(
      globalSharedPolicies: [.init(file: .claudeMd, agent: .claude): .orbeAppend])
    let unavailable = HarnessConfigSnapshot(
      isAvailable: false, unavailableReason: "down",
      trustRecords: [:], globalRoleAssignments: [:], workspaceRoleAssignments: [:],
      instructions: poisonedState)
    let unavailAll = HarnessSharedInstructionLoader.loadAll(target: nil, config: unavailable)
    XCTAssertFalse(unavailAll.isConfigAvailable)
    XCTAssertEqual(unavailAll.configUnavailableReason, "down")
    XCTAssertEqual(unavailAll.entries.map(\.status), [.skippedCliNative, .skippedCliNative])
    XCTAssertEqual(unavailAll.entries[0].policies[.claude], .defaultPolicy)
    XCTAssertEqual(unavailAll.untrustedCount, 0)
    let unavailTarget = HarnessSharedInstructionLoader.loadForCLI(
      .claude, target: target, config: unavailable)
    XCTAssertEqual(unavailTarget.entries.map(\.status), [.skippedCliNative, .skippedCliNative])

    // ② target == nil はグローバル未設定（cli-native）でも .repositoryUnresolved を返す。
    let unresolved = HarnessSharedInstructionLoader.loadAll(
      tabCwd: "relative/bad", workspaceRootPath: dir.path, config: .emptyAvailable)
    XCTAssertNil(unresolved.repositoryTarget)
    XCTAssertEqual(unresolved.entries.map(\.file), [.claudeMd, .agentsMd])
    XCTAssertEqual(
      unresolved.entries.map(\.status), [.repositoryUnresolved, .repositoryUnresolved])
    XCTAssertTrue(unresolved.entries.allSatisfy { !$0.canTrust && $0.filePath == nil })

    // ③ 対象 CLI のみ cli-native なら loadForCLI は未読込、loadAll は他 CLI の orbe-append で読込。
    let codexOnly = HarnessConfigSnapshot(
      isAvailable: true, unavailableReason: nil,
      trustRecords: [:], globalRoleAssignments: [:], workspaceRoleAssignments: [:],
      instructions: .init(
        globalSharedPolicies: [.init(file: .claudeMd, agent: .codex): .orbeAppend]))
    let forClaude = HarnessSharedInstructionLoader.loadForCLI(
      .claude, target: target, config: codexOnly)
    XCTAssertEqual(forClaude.entries.map(\.status), [.skippedCliNative, .skippedCliNative])
    let allSnap = HarnessSharedInstructionLoader.loadAll(target: target, config: codexOnly)
    XCTAssertEqual(allSnap.entries[0].filePath, "\(target.worktreeRoot)/CLAUDE.md")
    if case .invalid(let diag) = allSnap.entries[0].status {
      XCTAssertEqual(diag.code, .unsupportedFileType, "FIFO はブロックせず拒否")
    } else {
      XCTFail("FIFO は .invalid になるべき: \(allSnap.entries[0].status)")
    }
    XCTAssertEqual(allSnap.entries[1].status, .skippedCliNative, "AGENTS.md は未読込")

    let rootTarget = HarnessRepositoryTarget(
      worktreeRoot: "/", scope: try XCTUnwrap(.directory("/")))
    let rootSnap = HarnessSharedInstructionLoader.loadForCLI(
      .claude, target: rootTarget, config: .emptyAvailable)
    XCTAssertEqual(rootSnap.entries.map(\.filePath), ["/CLAUDE.md", "/AGENTS.md"])
  }

  /// 直下限定・生バイト名完全一致・境界内相対 symlink 許可・脱出/循環/壊れリンク/非通常ファイル/
  /// サイズ超過/NUL/不正 UTF-8 拒否・不在 `worktreeRoot` の `.absent` を守る。
  func testConfinementAndContentValidationRules() throws {
    let base = TestScratch.caseDir.appendingPathComponent("confine", isDirectory: true)
    let config = makeOrbeAppendConfig(agent: .claude, files: [.claudeMd, .agentsMd])

    // 1. git サブディレクトリ配下の CLAUDE.md は読まない。
    let repo = base.appendingPathComponent("repo", isDirectory: true)
    try TempGitRepo.place(at: repo)
    let sub = repo.appendingPathComponent("sub", isDirectory: true)
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    try Data("sub-only".utf8).write(to: sub.appendingPathComponent("CLAUDE.md"))
    let subSnap = HarnessSharedInstructionLoader.loadAll(
      tabCwd: sub.path, workspaceRootPath: repo.path, config: config)
    XCTAssertEqual(subSnap.entries[0].status, .absent, "worktree ルート直下のみ対象")

    // 2. 不在 worktreeRoot は .absent。
    let missingTarget = try XCTUnwrap(
      HarnessRepositoryTarget.resolve(path: base.appendingPathComponent("no-such-dir").path))
    let missingSnap = HarnessSharedInstructionLoader.loadForCLI(
      .claude, target: missingTarget, config: config)
    XCTAssertEqual(missingSnap.entries[0].status, .absent)

    // 3. 境界内相対 symlink 許可 + 直下エントリのみ生バイト完全一致（展開後は OS 規則）。
    try assertCaseMatchingAndRelativeSymlink(base: base, config: config)

    // 4. 脱出・絶対リンク・循環・壊れ・ディレクトリ・`.`・chmod 000・サイズ・NUL・不正 UTF-8。
    try assertInvalidSharedFilesRejected(base: base, config: config)
  }

  /// BOM 除去・改行正規化と生バイト SHA-256 照合、CLI 非依存信頼共有・記録非削除、
  /// 空/空白ファイルの信頼対象化と非出力、および linked worktree 共有・非 git 分離を守る。
  @MainActor
  func testBomLineEndingsSharedTrustAcrossClisAndLinkedWorktrees() throws {
    let base = TestScratch.caseDir.appendingPathComponent("trust-wt", isDirectory: true)
    let mainRepo = base.appendingPathComponent("main", isDirectory: true)
    try TempGitRepo.place(at: mainRepo)
    let linkedWt = base.appendingPathComponent("linked", isDirectory: true)
    XCTAssertTrue(
      GitRunner.shared.runSync(
        ["worktree", "add", "-q", linkedWt.path, "-b", "feat/shared"], cwd: mainRepo.path
      ).isSuccess)
    let plainDir = base.appendingPathComponent("plain", isDirectory: true)
    try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)

    let bomCrlf = Data([0xEF, 0xBB, 0xBF, 0xEF, 0xBB, 0xBF]) + Data("a\r\nb\rc".utf8)
    let blankWithBom = Data([0xEF, 0xBB, 0xBF]) + Data(" \t\r\n\u{3000}".utf8)
    try bomCrlf.write(to: mainRepo.appendingPathComponent("CLAUDE.md"))
    try bomCrlf.write(to: linkedWt.appendingPathComponent("CLAUDE.md"))
    try blankWithBom.write(to: mainRepo.appendingPathComponent("AGENTS.md"))
    try Data("plain-doc".utf8).write(to: plainDir.appendingPathComponent("CLAUDE.md"))

    let mainTarget = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: mainRepo.path))
    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .claude, scope: .repository(mainTarget.scope))
    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .codex, scope: .repository(mainTarget.scope))
    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .agentsMd, agent: .claude, scope: .repository(mainTarget.scope))

    let initial = HarnessSharedInstructionLoader.loadAll(
      tabCwd: mainRepo.path, workspaceRootPath: mainRepo.path, configStore: store)
    XCTAssertEqual(initial.untrustedCount, 2, "空白のみ AGENTS.md も信頼対象")
    guard
      case .loaded(let content, let digest, .untrusted, .notRecorded) = initial.entries[0].status
    else {
      return XCTFail("期待状態 .loaded(untrusted, notRecorded): \(initial.entries[0].status)")
    }
    XCTAssertEqual(content, "\u{FEFF}a\nb\nc", "先頭 BOM 1 個のみ除去し CRLF/CR を LF 化")
    XCTAssertTrue(initial.entries[0].canTrust)

    let blankDigest = try XCTUnwrap(initial.entries[1].digestSHA256)
    try store.setTrust(
      scope: mainTarget.scope, kind: .instructionFile, name: "CLAUDE.md", digestSHA256: digest)
    try store.setTrust(
      scope: mainTarget.scope, kind: .instructionFile, name: "AGENTS.md", digestSHA256: blankDigest)

    // CLI 非依存共有 + linked worktree 共有 + 空白ファイルは includedContent nil。
    let codexLinked = HarnessSharedInstructionLoader.loadForCLI(
      .codex,
      target: HarnessRepositoryTarget.resolve(path: linkedWt.path),
      config: store.snapshot())
    XCTAssertEqual(codexLinked.entries[0].includedContent, "\u{FEFF}a\nb\nc")
    XCTAssertFalse(codexLinked.entries[0].canTrust)
    let claudeMain = HarnessSharedInstructionLoader.loadForCLI(
      .claude, target: mainTarget, config: store.snapshot())
    XCTAssertNil(claudeMain.entries[1].includedContent, "空白のみは信頼後も出力しない")

    // linked 側だけ改行を LF へ変更 → 生バイト SHA-256 不一致で .digestChanged、信頼記録は非削除。
    try assertTamperCliNativeAndNonGitIsolation(
      linkedWt: linkedWt, plainDir: plainDir, mainTarget: mainTarget,
      originalDigest: digest, store: store)
  }
}

extension HarnessSharedInstructionLoaderTests {
  @MainActor
  private func assertTamperCliNativeAndNonGitIsolation(
    linkedWt: URL, plainDir: URL, mainTarget: HarnessRepositoryTarget,
    originalDigest: String, store: HarnessConfigStore
  ) throws {
    try (Data([0xEF, 0xBB, 0xBF, 0xEF, 0xBB, 0xBF]) + Data("a\nb\nc".utf8))
      .write(to: linkedWt.appendingPathComponent("CLAUDE.md"))
    let tampered = HarnessSharedInstructionLoader.loadForCLI(
      .claude,
      target: HarnessRepositoryTarget.resolve(path: linkedWt.path),
      config: store.snapshot())
    guard case .loaded(_, _, .untrusted, .digestChanged) = tampered.entries[0].status else {
      return XCTFail("改行変更でも .digestChanged になるべき: \(tampered.entries[0].status)")
    }
    XCTAssertEqual(
      store.trustedDigest(scope: mainTarget.scope, kind: .instructionFile, name: "CLAUDE.md"),
      originalDigest, "改変しても既存信頼記録を自動削除しない")

    try store.setSharedInstructionPolicy(
      .cliNative, file: .claudeMd, agent: .claude, scope: .repository(mainTarget.scope))
    XCTAssertEqual(
      store.trustedDigest(scope: mainTarget.scope, kind: .instructionFile, name: "CLAUDE.md"),
      originalDigest, "cli-native 戻しでも信頼記録を保持")

    let plainSnap = HarnessSharedInstructionLoader.loadAll(
      tabCwd: plainDir.path, workspaceRootPath: plainDir.path, configStore: store)
    XCTAssertEqual(plainSnap.entries[0].status, .skippedCliNative, "別スコープの上書きは非 git へ適用されない")
    let plainTarget = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: plainDir.path))
    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .claude, scope: .repository(plainTarget.scope))
    let plainStatus = HarnessSharedInstructionLoader.loadForCLI(
      .claude, target: plainTarget, config: store.snapshot()
    ).entries[0].status
    guard case .loaded("plain-doc", _, .untrusted, .notRecorded) = plainStatus else {
      return XCTFail("非 git でも directory スコープ上書きで読込できる: \(plainStatus)")
    }
  }
  private func assertCaseMatchingAndRelativeSymlink(
    base: URL, config: HarnessConfigSnapshot
  ) throws {
    let dir = base.appendingPathComponent("case-rel", isDirectory: true)
    let docs = dir.appendingPathComponent("docs", isDirectory: true)
    try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
    try Data("lower".utf8).write(to: dir.appendingPathComponent("claude.md"))
    try Data("inside".utf8).write(to: docs.appendingPathComponent("REAL.md"))
    try FileManager.default.createSymbolicLink(
      atPath: dir.appendingPathComponent("AGENTS.md").path,
      withDestinationPath: "docs/real.md")
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: dir.path))
    let mismatch = HarnessSharedInstructionLoader.loadForCLI(
      .claude, target: target, config: config)
    XCTAssertEqual(mismatch.entries[0].status, .absent, "生バイト不一致の claude.md は .absent")
    if case .loaded("inside", _, .untrusted, .notRecorded) = mismatch.entries[1].status {
    } else {
      XCTFail("symlink 先は展開後 OS 規則で解決する: \(mismatch.entries[1].status)")
    }

    try FileManager.default.removeItem(at: dir.appendingPathComponent("AGENTS.md"))
    try FileManager.default.createSymbolicLink(
      atPath: dir.appendingPathComponent("AGENTS.md").path,
      withDestinationPath: "docs/REAL.md")
    let ok = HarnessSharedInstructionLoader.loadForCLI(.claude, target: target, config: config)
    guard case .loaded(let body, _, .untrusted, .notRecorded) = ok.entries[1].status else {
      return XCTFail("境界内相対 symlink は許可: \(ok.entries[1].status)")
    }
    XCTAssertEqual(body, "inside")
  }

  private func assertInvalidSharedFilesRejected(
    base: URL, config: HarnessConfigSnapshot
  ) throws {
    let outside = base.appendingPathComponent("outside.md")
    try Data("secret".utf8).write(to: outside)
    let maxBytes = HarnessInstructionText.maxBytes

    for (name, target, code) in [
      ("abs-link", outside.path, HarnessCatalogDiagnosticCode.symlinkEscape),
      ("parent-escape", "../outside.md", .symlinkEscape),
      ("broken", "missing.md", .brokenSymlink),
      ("dot-link", ".", .notARegularFile),
    ] {
      try assertCase(base, name, config: config, expected: code) {
        try Self.link("CLAUDE.md", to: target, in: $0)
      }
    }
    try assertCase(base, "mid-escape", config: config, expected: .symlinkEscape) {
      try FileManager.default.createDirectory(
        at: $0.appendingPathComponent("sub"), withIntermediateDirectories: true)
      try Self.link("CLAUDE.md", to: "sub/../../outside.md", in: $0)
    }
    try assertCase(base, "loop", config: config, expected: .symlinkLoop) {
      try Self.link("CLAUDE.md", to: "AGENTS.md", in: $0)
      try Self.link("AGENTS.md", to: "CLAUDE.md", in: $0)
    }
    try assertCase(base, "dir-entry", config: config, expected: .notARegularFile) {
      try FileManager.default.createDirectory(
        at: $0.appendingPathComponent("CLAUDE.md"), withIntermediateDirectories: true)
    }
    for (name, bytes, code) in [
      (
        "too-large", Data(repeating: 0x78, count: maxBytes + 1),
        HarnessCatalogDiagnosticCode.fileTooLarge
      ),
      ("nul-byte", Data([0x61, 0x00, 0x62]), .forbiddenCharacter),
      ("bad-utf8", Data([0xFF, 0xFE]), .invalidUTF8),
    ] {
      try assertCase(base, name, config: config, expected: code) {
        try bytes.write(to: $0.appendingPathComponent("CLAUDE.md"))
      }
    }

    try assertExactLimitAndPermissionDenied(base: base, maxBytes: maxBytes, config: config)
  }

  private func assertExactLimitAndPermissionDenied(
    base: URL, maxBytes: Int, config: HarnessConfigSnapshot
  ) throws {
    let exactDir = base.appendingPathComponent("exact-1mib", isDirectory: true)
    try FileManager.default.createDirectory(at: exactDir, withIntermediateDirectories: true)
    try Data(repeating: 0x61, count: maxBytes).write(
      to: exactDir.appendingPathComponent("CLAUDE.md"))
    let exactStatus = try loadClaudeStatus(at: exactDir, config: config)
    guard case .loaded(let body, _, _, _) = exactStatus else {
      return XCTFail("1 MiB ちょうどが拒否された: \(exactStatus)")
    }
    XCTAssertEqual(body.utf8.count, maxBytes, "1 MiB ちょうどは受理")

    if geteuid() != 0 {
      let permDir = base.appendingPathComponent("no-perm", isDirectory: true)
      try FileManager.default.createDirectory(at: permDir, withIntermediateDirectories: true)
      let file = permDir.appendingPathComponent("CLAUDE.md")
      try Data("locked".utf8).write(to: file)
      try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
      defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
      }
      XCTAssertEqual(
        diagnosticCode(try loadClaudeStatus(at: permDir, config: config)), .permissionDenied)
    }
  }

  private func loadClaudeStatus(
    at dir: URL, config: HarnessConfigSnapshot
  ) throws -> HarnessSharedInstructionStatus {
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: dir.path))
    return HarnessSharedInstructionLoader.loadForCLI(.claude, target: target, config: config)
      .entries[0].status
  }

  private func assertCase(
    _ base: URL, _ name: String, config: HarnessConfigSnapshot,
    expected: HarnessCatalogDiagnosticCode, setup: (URL) throws -> Void,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let dir = base.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try setup(dir)
    let status = try loadClaudeStatus(at: dir, config: config)
    XCTAssertEqual(
      diagnosticCode(status), expected, "\(name): 実際 \(status)", file: file, line: line)
  }

  private static func link(_ name: String, to destination: String, in dir: URL) throws {
    try FileManager.default.createSymbolicLink(
      atPath: dir.appendingPathComponent(name).path, withDestinationPath: destination)
  }

  private func diagnosticCode(_ status: HarnessSharedInstructionStatus)
    -> HarnessCatalogDiagnosticCode?
  {
    if case .invalid(let diag) = status { return diag.code }
    return nil
  }

  private func makeOrbeAppendConfig(
    agent: HarnessAgentKind, files: [HarnessSharedInstructionFile]
  ) -> HarnessConfigSnapshot {
    let pairs = files.map {
      (HarnessSharedPolicyKey(file: $0, agent: agent), HarnessSharedInstructionMode.orbeAppend)
    }
    return HarnessConfigSnapshot(
      isAvailable: true, unavailableReason: nil,
      trustRecords: [:], globalRoleAssignments: [:], workspaceRoleAssignments: [:],
      instructions: .init(globalSharedPolicies: Dictionary(uniqueKeysWithValues: pairs)))
  }
}
