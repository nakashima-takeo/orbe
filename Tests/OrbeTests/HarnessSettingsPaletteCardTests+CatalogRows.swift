import AppKit
import Darwin
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネス カタログ一覧行の実描画（`PaletteCard`＋AX）の回帰境界——役割一覧 2 タブでの
/// DB 利用不可／不正役割名時フォールバック「親を継承」抑止、およびスキル・役割一覧ユーザー層の
/// 「保護中」表示条件を守る。
extension HarnessSettingsPaletteCardTests {
  func renderCardAXNodes(
    model: PaletteModel, maxHeight: CGFloat, l10n: LocalizationStore
  ) throws -> (window: NSWindow, nodes: [AXNode]) {
    let card = PaletteCard(model: model, maxHeight: maxHeight)
      .frame(width: 560)
      .environment(\.localization, l10n)
    let window = host(NSHostingView(rootView: card), size: NSSize(width: 560, height: maxHeight))
    return (window, try accessibilityNodes(in: window))
  }

  func findTextNode(_ text: String, in nodes: [AXNode]) -> (index: Int, node: AXNode)? {
    for (idx, node) in nodes.enumerated() where node.stringValue == text || node.title == text {
      return (idx, node)
    }
    return nil
  }

  private func renderSingleRowAXNodes(
    _ item: PaletteModel.RowItem, l10n: LocalizationStore
  ) throws -> (window: NSWindow, nodes: [AXNode]) {
    let model = PaletteModel()
    model.fieldVisible = false
    model.rows = [item]
    return try renderCardAXNodes(model: model, maxHeight: 160, l10n: l10n)
  }

  private func rowAXTexts(
    _ item: PaletteModel.RowItem, l10n: LocalizationStore
  ) throws -> [String] {
    try renderSingleRowAXNodes(item, l10n: l10n).nodes.compactMap { $0.stringValue ?? $0.title }
  }

  private func writeCatalogSkill(at dir: URL, name: String) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data("---\nname: \(name)\ndescription: desc\n---\nbody\n".utf8)
      .write(to: dir.appendingPathComponent("SKILL.md"))
  }

  private func writeCatalogRole(
    at file: URL, content: String = "---\ndescription: role\n---\nbody\n"
  ) throws {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(content.utf8).write(to: file)
  }

  private func makeCatalogContext(
    store: HarnessConfigStore, repoDir: URL, userRoot: URL, workspaceId: UUID
  ) throws -> HarnessSettingsContext {
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    return HarnessSettingsContext(
      configStore: store, workspaceId: workspaceId, workspaceName: "main",
      workspaceRootPath: repoDir.path, tabCwd: repoDir.path, repositoryTarget: target,
      effectiveHarnessDefaultAgent: .claude, userRoot: userRoot,
      scheduleDebounce: { _, _ in {} }, copyToClipboard: { _ in })
  }

  private func verifyRoleListDbUnavailableRows(
    offCtx: HarnessSettingsContext,
    populatedSnapshot: HarnessConfigSnapshot, revOnTitleX: CGFloat, l10n: LocalizationStore
  ) throws {
    let inherit = l10n.string(.settingsHarnessRoleInheritParent)
    let globalLbl = l10n.string(.settingsHarnessRoleGlobalLabel)
    let wsLbl = l10n.string(.settingsHarnessRoleWsOverride)
    let offSnap = offCtx.configStore.snapshot()
    let offFull = offCtx.loadFullCatalog(config: offSnap).full

    let catOff = HarnessRoleRows.buildCatalogList(
      full: offFull, configSnapshot: offSnap, context: offCtx, overviewError: nil, l10n: l10n)
    let revOffIdx = try XCTUnwrap(
      catOff.kinds.firstIndex(of: .role(HarnessRoleIdentity(name: "reviewer", source: .user))))
    XCTAssertFalse(try rowAXTexts(catOff.items[revOffIdx], l10n: l10n).contains(inherit))

    let assignOff = HarnessRoleRows.buildAssignmentsList(
      full: offFull, configSnapshot: populatedSnapshot, context: offCtx, overviewError: nil,
      l10n: l10n)
    for roleName in ["reviewer", "assigned", "ws-role"] {
      let idx = try XCTUnwrap(assignOff.kinds.firstIndex(of: .roleName(roleName)))
      let rendered = try renderSingleRowAXNodes(assignOff.items[idx], l10n: l10n)
      let texts = rendered.nodes.compactMap { $0.stringValue ?? $0.title }
      XCTAssertFalse(texts.contains(inherit), "DB 不可 \(roleName): 親を継承を出さない")
      XCTAssertFalse(texts.contains(globalLbl), "DB 不可 \(roleName): グローバル由来を出さない")
      XCTAssertFalse(texts.contains(wsLbl), "DB 不可 \(roleName): workspace 由来を出さない")
      if roleName == "reviewer" {
        let revOffTitleX = try XCTUnwrap(findTextNode("reviewer", in: rendered.nodes))
          .node.frame.minX
        XCTAssertGreaterThan(
          revOnTitleX - revOffTitleX, 10, "DB 不可時は先頭ドット（leading）を描画しない")
      }
    }
  }

  /// 役割一覧 2 タブ（`定義・信頼` / `割り当て`）で、設定 DB 利用不可時および不正役割名時に
  /// フォールバック値「親を継承」と由来表示・先頭由来ドットが表示されないことを実描画で検証する。
  func testRoleListBothTabsOmitInheritFallbackWhenDbUnavailableOrInvalidName() throws {
    enableSwiftUIAccessibility()
    let l10n = LocalizationStore(language: .ja)
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("role-rows-fallback", git: true)
    let userRoot = try makeDir("role-rows-fallback-user", git: false)
    let wsId = UUID()
    try writeCatalogRole(at: userRoot.appendingPathComponent("roles/reviewer.md"))
    try writeCatalogRole(at: userRoot.appendingPathComponent("roles/assigned.md"))
    try writeCatalogRole(at: userRoot.appendingPathComponent("roles/ws-role.md"))
    try writeCatalogRole(at: repoDir.appendingPathComponent(".orbe/roles/BadName.md"))
    try store.setRoleAssignment(
      HarnessRoleAssignment(kind: .claude, model: nil), for: "assigned", scope: .global)
    try store.setRoleAssignment(
      HarnessRoleAssignment(kind: .codex, model: nil), for: "ws-role", scope: .workspace(wsId))

    let inherit = l10n.string(.settingsHarnessRoleInheritParent)
    let openCtx = try makeCatalogContext(
      store: store, repoDir: repoDir, userRoot: userRoot, workspaceId: wsId)
    let openSnap = store.snapshot()
    let openFull = openCtx.loadFullCatalog(config: openSnap).full

    // 1. 定義・信頼タブ: 陽性対照（有効名＋DB 可）は親を継承表示、不正名は非表示。
    let catOn = HarnessRoleRows.buildCatalogList(
      full: openFull, configSnapshot: openSnap, context: openCtx, overviewError: nil, l10n: l10n)
    let revOnIdx = try XCTUnwrap(
      catOn.kinds.firstIndex(of: .role(HarnessRoleIdentity(name: "reviewer", source: .user))))
    let badOnIdx = try XCTUnwrap(
      catOn.kinds.firstIndex(of: .role(HarnessRoleIdentity(name: "BadName", source: .repository))))
    XCTAssertTrue(try rowAXTexts(catOn.items[revOnIdx], l10n: l10n).contains(inherit))
    let badTexts = try rowAXTexts(catOn.items[badOnIdx], l10n: l10n)
    XCTAssertTrue(badTexts.contains("BadName"))
    XCTAssertFalse(badTexts.contains(inherit), "不正役割名行にはフォールバック『親を継承』を出さない")

    // 2. 割り当てタブ陽性対照: 継承・グローバル・workspace 上書き表示と先頭ドットの X 位置を取得。
    let assignOn = HarnessRoleRows.buildAssignmentsList(
      full: openFull, configSnapshot: openSnap, context: openCtx, overviewError: nil, l10n: l10n)
    let aRevOn = try XCTUnwrap(assignOn.kinds.firstIndex(of: .roleName("reviewer")))
    let aGloOn = try XCTUnwrap(assignOn.kinds.firstIndex(of: .roleName("assigned")))
    let aWsOn = try XCTUnwrap(assignOn.kinds.firstIndex(of: .roleName("ws-role")))
    let revOnRender = try renderSingleRowAXNodes(assignOn.items[aRevOn], l10n: l10n)
    let revOnTitleX = try XCTUnwrap(findTextNode("reviewer", in: revOnRender.nodes)).node.frame.minX
    XCTAssertTrue(revOnRender.nodes.compactMap { $0.stringValue ?? $0.title }.contains(inherit))
    XCTAssertTrue(
      try rowAXTexts(assignOn.items[aGloOn], l10n: l10n)
        .contains(l10n.string(.settingsHarnessRoleGlobalLabel)))
    XCTAssertTrue(
      try rowAXTexts(assignOn.items[aWsOn], l10n: l10n)
        .contains(l10n.string(.settingsHarnessRoleWsOverride)))

    // 3. DB 利用不可時: 両タブで親を継承・由来表示・先頭ドットをすべて抑止。
    let refused = HarnessConfigStore(opening: .refused("locked"))
    let offCtx = try makeCatalogContext(
      store: refused, repoDir: repoDir, userRoot: userRoot, workspaceId: wsId)
    try verifyRoleListDbUnavailableRows(
      offCtx: offCtx, populatedSnapshot: openSnap, revOnTitleX: revOnTitleX, l10n: l10n)
  }

  private func skillRowTexts(
    _ built: HarnessSkillRows.BuildResult, name: String, source: HarnessRoleSource,
    l10n: LocalizationStore
  ) throws -> [String] {
    let idx = try XCTUnwrap(
      built.kinds.firstIndex(of: .skill(HarnessSkillIdentity(name: name, source: source))))
    return try rowAXTexts(built.items[idx], l10n: l10n)
  }

  private func roleRowTexts(
    _ built: HarnessRoleRows.CatalogBuildResult, name: String, source: HarnessRoleSource,
    l10n: LocalizationStore
  ) throws -> [String] {
    let idx = try XCTUnwrap(
      built.kinds.firstIndex(of: .role(HarnessRoleIdentity(name: name, source: source))))
    return try rowAXTexts(built.items[idx], l10n: l10n)
  }

  private func verifySkippedCandidateProtection(
    ctx: HarnessSettingsContext, snapshot: HarnessConfigSnapshot, l10n: LocalizationStore
  ) throws {
    let protected = l10n.string(.settingsHarnessCatNoteProtected)
    let skippedSkill = HarnessSkillCatalogEntry(
      identity: HarnessSkillIdentity(name: "dup-skip", source: .user),
      directoryPath: "/tmp/dup-skip", filePath: "/tmp/dup-skip/SKILL.md",
      description: "desc", body: "body", digestSHA256: nil, trustState: .trusted,
      untrustedReason: nil, validity: .valid, diagnostics: [], isActive: true, canTrust: false,
      overrideStatus: .protectedFromCandidate)
    let skippedRole = HarnessRoleCatalogEntry(
      identity: HarnessRoleIdentity(name: "dup-skip", source: .user),
      filePath: "/tmp/dup-skip.md", description: "desc", body: "body",
      allowedSkillNames: [], allowedRoleNames: [], digestSHA256: nil, trustState: .trusted,
      untrustedReason: nil, validity: .valid, diagnostics: [], isActive: true, canTrust: false,
      overrideStatus: .protectedFromCandidate, resolvedSkills: [], heldSkills: [],
      resolvedRoles: [], heldRoles: [],
      assignmentResolution: HarnessResolvedRoleAssignment(
        assignment: nil, source: .inherited, globalAssignment: nil, workspaceOverride: nil))
    for dbAvailable in [true, false] {
      let synthFull = HarnessCatalogFullView(
        repositoryTarget: ctx.repositoryTarget, isConfigAvailable: dbAvailable,
        configUnavailableReason: dbAvailable ? nil : "locked",
        skills: [skippedSkill], roles: [skippedRole],
        skippedRepositorySkills: ["dup-skip"], skippedRepositoryRoles: ["dup-skip"],
        layerDiagnostics: [], userSkillsIncomplete: false, userRolesIncomplete: false,
        repositorySkillsIncomplete: false, repositoryRolesIncomplete: false)
      let skBuilt = HarnessSkillRows.buildList(
        full: synthFull, configSnapshot: snapshot, context: ctx, overviewError: nil, l10n: l10n)
      let rlBuilt = HarnessRoleRows.buildCatalogList(
        full: synthFull, configSnapshot: snapshot, context: ctx, overviewError: nil, l10n: l10n)
      XCTAssertEqual(
        try skillRowTexts(skBuilt, name: "dup-skip", source: .user, l10n: l10n)
          .contains { $0.contains(protected) }, dbAvailable, "未読込スキル候補の保護中（db=\(dbAvailable)）")
      XCTAssertEqual(
        try roleRowTexts(rlBuilt, name: "dup-skip", source: .user, l10n: l10n)
          .contains { $0.contains(protected) }, dbAvailable, "未読込役割候補の保護中（db=\(dbAvailable)）")
    }
  }

  private func verifySkillProtectedConditions(
    repoDir: URL, userRoot: URL, store: HarnessConfigStore, l10n: LocalizationStore
  ) throws {
    let protected = l10n.string(.settingsHarnessCatNoteProtected)
    let candidate = l10n.string(.settingsHarnessCatNoteCandidate)
    for name in ["dup-ok", "dup-bad", "dup-unreadable"] {
      try writeCatalogSkill(at: userRoot.appendingPathComponent("skills/\(name)"), name: name)
    }
    try writeCatalogSkill(at: repoDir.appendingPathComponent(".orbe/skills/dup-ok"), name: "dup-ok")
    try FileManager.default.createDirectory(
      at: repoDir.appendingPathComponent(".orbe/skills/dup-bad", isDirectory: true),
      withIntermediateDirectories: true)
    let unreadableDir = repoDir.appendingPathComponent(
      ".orbe/skills/dup-unreadable", isDirectory: true)
    try writeCatalogSkill(at: unreadableDir, name: "dup-unreadable")
    chmod(unreadableDir.path, 0o000)
    defer { chmod(unreadableDir.path, 0o755) }

    let wsId = UUID()
    let openCtx = try makeCatalogContext(
      store: store, repoDir: repoDir, userRoot: userRoot, workspaceId: wsId)
    let listOn = HarnessSkillRows.buildList(
      full: openCtx.loadFullCatalog(config: store.snapshot()).full,
      configSnapshot: store.snapshot(), context: openCtx, overviewError: nil, l10n: l10n)
    XCTAssertTrue(
      try skillRowTexts(listOn, name: "dup-ok", source: .repository, l10n: l10n)
        .contains { $0.contains(candidate) })
    XCTAssertTrue(
      try skillRowTexts(listOn, name: "dup-ok", source: .user, l10n: l10n)
        .contains { $0.contains(protected) })
    XCTAssertFalse(
      try skillRowTexts(listOn, name: "dup-bad", source: .user, l10n: l10n)
        .contains { $0.contains(protected) })
    XCTAssertFalse(
      try skillRowTexts(listOn, name: "dup-unreadable", source: .user, l10n: l10n)
        .contains { $0.contains(protected) })

    let refused = HarnessConfigStore(opening: .refused("locked"))
    let offCtx = try makeCatalogContext(
      store: refused, repoDir: repoDir, userRoot: userRoot, workspaceId: wsId)
    let listOff = HarnessSkillRows.buildList(
      full: offCtx.loadFullCatalog(config: refused.snapshot()).full,
      configSnapshot: refused.snapshot(), context: offCtx, overviewError: nil, l10n: l10n)
    XCTAssertFalse(
      try skillRowTexts(listOff, name: "dup-ok", source: .user, l10n: l10n)
        .contains { $0.contains(protected) })
  }

  private func verifyRoleProtectedConditions(
    repoDir: URL, userRoot: URL, store: HarnessConfigStore, l10n: LocalizationStore
  ) throws {
    let protected = l10n.string(.settingsHarnessCatNoteProtected)
    let candidate = l10n.string(.settingsHarnessCatNoteCandidate)
    for name in ["dup-ok", "dup-bad", "dup-unreadable"] {
      try writeCatalogRole(at: userRoot.appendingPathComponent("roles/\(name).md"))
    }
    try writeCatalogRole(at: repoDir.appendingPathComponent(".orbe/roles/dup-ok.md"))
    try writeCatalogRole(
      at: repoDir.appendingPathComponent(".orbe/roles/dup-bad.md"),
      content: "---\ninvalid_key: [unclosed\n---\nbody\n")
    let unreadableFile = repoDir.appendingPathComponent(".orbe/roles/dup-unreadable.md")
    try writeCatalogRole(at: unreadableFile)
    chmod(unreadableFile.path, 0o000)
    defer { chmod(unreadableFile.path, 0o644) }

    let wsId = UUID()
    let openCtx = try makeCatalogContext(
      store: store, repoDir: repoDir, userRoot: userRoot, workspaceId: wsId)
    let listOn = HarnessRoleRows.buildCatalogList(
      full: openCtx.loadFullCatalog(config: store.snapshot()).full,
      configSnapshot: store.snapshot(), context: openCtx, overviewError: nil, l10n: l10n)
    XCTAssertTrue(
      try roleRowTexts(listOn, name: "dup-ok", source: .repository, l10n: l10n)
        .contains { $0.contains(candidate) })
    XCTAssertTrue(
      try roleRowTexts(listOn, name: "dup-ok", source: .user, l10n: l10n)
        .contains { $0.contains(protected) })
    XCTAssertFalse(
      try roleRowTexts(listOn, name: "dup-bad", source: .user, l10n: l10n)
        .contains { $0.contains(protected) })
    XCTAssertFalse(
      try roleRowTexts(listOn, name: "dup-unreadable", source: .user, l10n: l10n)
        .contains { $0.contains(protected) })

    let refused = HarnessConfigStore(opening: .refused("locked"))
    let offCtx = try makeCatalogContext(
      store: refused, repoDir: repoDir, userRoot: userRoot, workspaceId: wsId)
    let listOff = HarnessRoleRows.buildCatalogList(
      full: offCtx.loadFullCatalog(config: refused.snapshot()).full,
      configSnapshot: refused.snapshot(), context: offCtx, overviewError: nil, l10n: l10n)
    XCTAssertFalse(
      try roleRowTexts(listOff, name: "dup-ok", source: .user, l10n: l10n)
        .contains { $0.contains(protected) })
  }

  /// スキル・役割一覧のユーザー層に「保護中」が付くのは設定 DB 利用可能かつ同名の信頼可能または
  /// サイズ上限未読込リポジトリ候補があるときのみで、不正・読込不能・DB 不可では付かないことを検証する。
  func testCatalogListsShowProtectedNoteOnlyForTrustableOrSkippedRepoCandidateWhenDbAvailable()
    throws
  {
    enableSwiftUIAccessibility()
    let l10n = LocalizationStore(language: .ja)
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let skRepo = try makeDir("prot-sk-repo", git: true)
    let skUser = try makeDir("prot-sk-user", git: false)
    try verifySkillProtectedConditions(repoDir: skRepo, userRoot: skUser, store: store, l10n: l10n)
    try verifyRoleProtectedConditions(
      repoDir: try makeDir("prot-rl-repo", git: true),
      userRoot: try makeDir("prot-rl-user", git: false), store: store, l10n: l10n)
    let ctx = try makeCatalogContext(
      store: store, repoDir: skRepo, userRoot: skUser, workspaceId: UUID())
    try verifySkippedCandidateProtection(ctx: ctx, snapshot: store.snapshot(), l10n: l10n)
  }
}
