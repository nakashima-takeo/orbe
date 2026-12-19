import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// `HarnessSkillDetailView` / `HarnessRoleDetailView` の実描画（`NSHostingView`＋AX 走査）で、
/// 説明文の切り詰め・不可視文字警告と原文コピー、上書き警告バナー条件、役割の参照権限カード境界、
/// 担当割り当てカードの不正名非表示・DB 利用不可表示、およびスキル挿入ボタンの転落時再描画を守る。
extension HarnessSettingsPaletteCardTests {
  private func renderDetailAXNodes<V: View>(
    _ view: V, language: Language = .ja
  ) throws -> [AXNode] {
    let l10n = LocalizationStore(language: language)
    let hosted = view.frame(width: 520).environment(\.localization, l10n)
    let win = host(NSHostingView(rootView: hosted), size: NSSize(width: 520, height: 760))
    return try accessibilityNodes(in: win)
  }

  private func axTexts(in nodes: [AXNode]) -> [String] {
    nodes.compactMap { $0.stringValue ?? $0.title }
  }

  private func makeSkillEntry(
    name: String = "check",
    source: HarnessRoleSource = .repository,
    description: String? = "desc",
    body: String? = "通常の本文",
    validity: HarnessEntryValidity = .valid,
    untrustedReason: HarnessUntrustedReason? = .notRecorded,
    diagnostics: [HarnessCatalogDiagnostic] = [],
    canTrust: Bool = true,
    overrideStatus: HarnessOverrideStatus = .none
  ) -> HarnessSkillCatalogEntry {
    HarnessSkillCatalogEntry(
      identity: HarnessSkillIdentity(name: name, source: source),
      directoryPath: "/tmp/\(name)", filePath: "/tmp/\(name)/SKILL.md",
      description: description, body: body,
      digestSHA256: validity == .valid ? String(repeating: "a", count: 64) : nil,
      trustState: canTrust ? .untrusted : .trusted, untrustedReason: untrustedReason,
      validity: validity, diagnostics: diagnostics,
      isActive: !canTrust && validity == .valid, canTrust: canTrust, overrideStatus: overrideStatus)
  }

  private func makeRoleEntry(
    name: String = "reviewer",
    source: HarnessRoleSource = .repository,
    description: String? = "desc",
    body: String? = "通常の本文",
    allowedSkills: [String] = [],
    allowedRoles: [String] = [],
    validity: HarnessEntryValidity = .valid,
    untrustedReason: HarnessUntrustedReason? = .notRecorded,
    diagnostics: [HarnessCatalogDiagnostic] = [],
    canTrust: Bool = true,
    overrideStatus: HarnessOverrideStatus = .none
  ) -> HarnessRoleCatalogEntry {
    HarnessRoleCatalogEntry(
      identity: HarnessRoleIdentity(name: name, source: source),
      filePath: "/tmp/\(name).md",
      description: description, body: body,
      allowedSkillNames: allowedSkills, allowedRoleNames: allowedRoles,
      digestSHA256: validity == .valid ? String(repeating: "b", count: 64) : nil,
      trustState: canTrust ? .untrusted : .trusted, untrustedReason: untrustedReason,
      validity: validity, diagnostics: diagnostics,
      isActive: !canTrust && validity == .valid, canTrust: canTrust, overrideStatus: overrideStatus,
      resolvedSkills: [], heldSkills: [], resolvedRoles: [], heldRoles: [])
  }

  /// `body != nil`（クリーン本文）でも `description` のみの切り詰め／ZWSP でヘッダ側へ警告・
  /// 実効説明・「説明の原文をコピー」が出て完全な `raw` が渡り、本文プレビューには誤警告が出ないことを検証する。
  func testDetailViewsShowDescriptionWarningsEffectiveTextAndCopyRawWithoutBodyFalsePositive()
    throws
  {
    enableSwiftUIAccessibility()
    let l10n = LocalizationStore(language: .ja)

    // 1. スキル詳細: \t*1024 + "INJECT" → 切り詰め警告・実効説明・原文コピー（完全 raw）。
    let padRaw = String(repeating: "\t", count: 1_024) + "INJECT"
    var copied: [String] = []
    let padModel = HarnessSkillDetailModel(
      entry: makeSkillEntry(description: padRaw, body: "クリーンな本文"),
      trustedDigest: nil, isConfigAvailable: true, canInsertIntoComposer: false, errorMessage: nil)
    let padNodes = try renderDetailAXNodes(
      HarnessSkillDetailView(
        model: padModel, onTrust: {}, onInsert: {}, onRevoke: {},
        onCopyRawText: { copied.append($0) }))
    let padTexts = axTexts(in: padNodes)
    XCTAssertTrue(padTexts.contains(l10n.string(.settingsHarnessCatDescTruncWarn)))
    XCTAssertTrue(padTexts.contains(l10n.string(.settingsHarnessCatEffectiveDescTitle)))
    XCTAssertTrue(padTexts.contains("INJECT"), "実行時注入される実効説明が表示される")
    XCTAssertFalse(padTexts.contains(l10n.string(.settingsHarnessCatHiddenWarn)))
    let padCopyBtn = try XCTUnwrap(
      findButton(titled: l10n.string(.settingsHarnessCatCopyRawDesc), in: padNodes))
    XCTAssertTrue(padCopyBtn.performPress())
    XCTAssertEqual(copied, [padRaw], "説明の原文コピーへ未加工 raw 全文が渡る")

    // 2. スキル／役割詳細: ZWSP のみの description + クリーン body → 不可視文字警告はヘッダ 1 件のみ。
    let zwspRaw = "安全\u{200B}説明"
    copied = []
    let roleModel = HarnessRoleDetailModel(
      entry: makeRoleEntry(description: zwspRaw, body: "クリーンな本文"),
      trustedDigest: nil, priority: nil, isConfigAvailable: true, errorMessage: nil)
    let roleNodes = try renderDetailAXNodes(
      HarnessRoleDetailView(
        model: roleModel, onTrust: {}, onRevoke: {}, onOpenAssignment: {},
        onCopyRawText: { copied.append($0) }))
    let roleTexts = axTexts(in: roleNodes)
    let hiddenWarn = l10n.string(.settingsHarnessCatHiddenWarn)
    XCTAssertEqual(
      roleTexts.filter { $0 == hiddenWarn }.count, 1,
      "body がクリーンなら不可視文字警告はヘッダ側の 1 件のみで本文プレビューには出ない")
    XCTAssertTrue(roleTexts.contains(l10n.string(.settingsHarnessCatEffectiveDescTitle)))
    let roleCopyBtn = try XCTUnwrap(
      findButton(titled: l10n.string(.settingsHarnessCatCopyRawDesc), in: roleNodes))
    XCTAssertTrue(roleCopyBtn.performPress())
    XCTAssertEqual(copied, [zwspRaw])

    // 3. 空白のみ description の空実効表示、および HarnessUntrustedBodyPreview 単体の非誤警告。
    let wsModel = HarnessSkillDetailModel(
      entry: makeSkillEntry(description: "   \t  ", body: "クリーン"),
      trustedDigest: nil, isConfigAvailable: true, canInsertIntoComposer: false, errorMessage: nil)
    let wsTexts = axTexts(
      in: try renderDetailAXNodes(
        HarnessSkillDetailView(
          model: wsModel, onTrust: {}, onInsert: {}, onRevoke: {}, onCopyRawText: { _ in })))
    XCTAssertTrue(wsTexts.contains(l10n.string(.settingsHarnessCatEffectiveDescEmpty)))

    let cleanPreview = HarnessTextSanitizer.formatForUntrustedDisplay("通常の本文")
    let bodyNodes = try renderDetailAXNodes(
      HarnessUntrustedBodyPreview(
        rawBody: "通常の本文", bodyPreview: cleanPreview, resetKey: "k", onCopyRawBody: { _ in }))
    XCTAssertFalse(axTexts(in: bodyNodes).contains(hiddenWarn))
  }

  private func assertSkillOverrideWarning(
    _ entry: HarnessSkillCatalogEntry, dbAvailable: Bool, expected: Bool, label: String
  ) throws {
    let l10n = LocalizationStore(language: .ja)
    let model = HarnessSkillDetailModel(
      entry: entry, trustedDigest: nil, isConfigAvailable: dbAvailable,
      canInsertIntoComposer: false, errorMessage: nil)
    let texts = axTexts(
      in: try renderDetailAXNodes(
        HarnessSkillDetailView(
          model: model, onTrust: {}, onInsert: {}, onRevoke: {}, onCopyRawText: { _ in })))
    XCTAssertEqual(
      texts.contains(l10n.string(.settingsHarnessSkillOverrideWarn)), expected, "スキル \(label)")
  }

  private func assertRoleOverrideWarning(
    _ entry: HarnessRoleCatalogEntry, dbAvailable: Bool, expected: Bool, label: String
  ) throws {
    let l10n = LocalizationStore(language: .ja)
    let model = HarnessRoleDetailModel(
      entry: entry, trustedDigest: nil, priority: nil, isConfigAvailable: dbAvailable,
      errorMessage: nil)
    let texts = axTexts(
      in: try renderDetailAXNodes(
        HarnessRoleDetailView(
          model: model, onTrust: {}, onRevoke: {}, onOpenAssignment: {}, onCopyRawText: { _ in })))
    XCTAssertEqual(
      texts.contains(l10n.string(.settingsHarnessRoleOverrideWarn)), expected, "役割 \(label)")
  }

  /// 詳細画面の上書き警告バナーが未信頼・変更ありの信頼可能候補にのみ表示され、
  /// 不正・読込不能・DB 利用不可では同名ユーザー層があっても表示されないことを実描画で検証する。
  func testDetailViewsShowOverrideWarningOnlyForTrustableCandidates() throws {
    enableSwiftUIAccessibility()
    try assertSkillOverrideWarning(
      makeSkillEntry(canTrust: true, overrideStatus: .overrideCandidate),
      dbAvailable: true, expected: true, label: "untrusted")
    try assertSkillOverrideWarning(
      makeSkillEntry(
        body: nil, validity: .invalid, untrustedReason: .digestUnavailable,
        diagnostics: [.error(.missingSkillFile, "missing")], canTrust: false,
        overrideStatus: .overrideCandidate),
      dbAvailable: true, expected: false, label: "invalid")
    try assertSkillOverrideWarning(
      makeSkillEntry(
        body: nil, validity: .invalid, untrustedReason: .digestUnavailable,
        diagnostics: [.error(.permissionDenied, "denied")], canTrust: false,
        overrideStatus: .overrideCandidate),
      dbAvailable: true, expected: false, label: "unreadable")
    try assertSkillOverrideWarning(
      makeSkillEntry(canTrust: true, overrideStatus: .overrideCandidate),
      dbAvailable: false, expected: false, label: "db-off")

    try assertRoleOverrideWarning(
      makeRoleEntry(canTrust: true, overrideStatus: .overrideCandidate),
      dbAvailable: true, expected: true, label: "untrusted")
    try assertRoleOverrideWarning(
      makeRoleEntry(
        body: nil, validity: .invalid, untrustedReason: .digestUnavailable,
        diagnostics: [.error(.unreadable, "err")], canTrust: false,
        overrideStatus: .overrideCandidate),
      dbAvailable: true, expected: false, label: "invalid")
    try assertRoleOverrideWarning(
      makeRoleEntry(canTrust: true, overrideStatus: .overrideCandidate),
      dbAvailable: false, expected: false, label: "db-off")
  }

  /// `HarnessRoleDetailView` の参照権限カードが `body == nil` 時は非表示、宣言参照空のときは「指定なし」、
  /// 宣言参照が全件未知参照のときは「指定なし」ではなく未解決注記を出すことを実描画で検証する。
  func testRoleDetailReferencesCardHidesWithoutBodyAndShowsUnresolvedNote() throws {
    enableSwiftUIAccessibility()
    let l10n = LocalizationStore(language: .ja)
    let title = l10n.string(.settingsHarnessRoleRefsTitle)
    let emptyText = l10n.string(.settingsHarnessRoleRefsEmpty)
    let unresolvedText = l10n.string(.settingsHarnessRoleRefsUnresolved)

    let noBodyModel = HarnessRoleDetailModel(
      entry: makeRoleEntry(
        body: nil, validity: .invalid, diagnostics: [.error(.unreadable, "err")], canTrust: false),
      trustedDigest: nil, priority: nil, isConfigAvailable: true, errorMessage: nil)
    let noBodyTexts = axTexts(
      in: try renderDetailAXNodes(
        HarnessRoleDetailView(
          model: noBodyModel, onTrust: {}, onRevoke: {}, onOpenAssignment: {},
          onCopyRawText: { _ in })))
    XCTAssertFalse(noBodyTexts.contains(title), "body == nil では参照権限カードを出さない")
    XCTAssertFalse(noBodyTexts.contains(emptyText))

    let emptyDeclModel = HarnessRoleDetailModel(
      entry: makeRoleEntry(body: "本文", allowedSkills: [], allowedRoles: []),
      trustedDigest: nil, priority: nil, isConfigAvailable: true, errorMessage: nil)
    let emptyDeclTexts = axTexts(
      in: try renderDetailAXNodes(
        HarnessRoleDetailView(
          model: emptyDeclModel, onTrust: {}, onRevoke: {}, onOpenAssignment: {},
          onCopyRawText: { _ in })))
    XCTAssertTrue(emptyDeclTexts.contains(title))
    XCTAssertTrue(emptyDeclTexts.contains(emptyText))
    XCTAssertFalse(emptyDeclTexts.contains(unresolvedText))

    let missingOnlyModel = HarnessRoleDetailModel(
      entry: makeRoleEntry(
        body: "本文", allowedSkills: ["missing-skill"], allowedRoles: [],
        validity: .invalid,
        diagnostics: [.error(.unknownSkillReference("missing-skill"), "missing")],
        canTrust: false),
      trustedDigest: nil, priority: nil, isConfigAvailable: true, errorMessage: nil)
    let missingTexts = axTexts(
      in: try renderDetailAXNodes(
        HarnessRoleDetailView(
          model: missingOnlyModel, onTrust: {}, onRevoke: {}, onOpenAssignment: {},
          onCopyRawText: { _ in })))
    XCTAssertTrue(missingTexts.contains(title))
    XCTAssertTrue(missingTexts.contains(unresolvedText), "未知参照のみでは未解決注記を出す")
    XCTAssertFalse(missingTexts.contains(emptyText), "未知参照のみを『指定なし』と偽らない")
  }

  private func renderRoleDetailNodes(
    name: String,
    source: HarnessRoleSource,
    validity: HarnessEntryValidity = .valid,
    canTrust: Bool = true,
    isConfigAvailable: Bool,
    onOpenAssignment: @escaping () -> Void = {}
  ) throws -> [AXNode] {
    let model = HarnessRoleDetailModel(
      entry: makeRoleEntry(name: name, source: source, validity: validity, canTrust: canTrust),
      trustedDigest: nil,
      priority: HarnessResolvedRoleFallbackPriority(
        effectiveChain: [], source: .unset, globalRoleChain: [], workspaceRoleOverride: nil),
      isConfigAvailable: isConfigAvailable, errorMessage: nil)
    return try renderDetailAXNodes(
      HarnessRoleDetailView(
        model: model, onTrust: {}, onRevoke: {}, onOpenAssignment: onOpenAssignment,
        onCopyRawText: { _ in }))
  }

  /// `HarnessRoleDetailView` で有効名＋DB 利用可能時の陽性対照（カード・継承表示・割り当てボタン）、
  /// `!isValidRoleName` 時の担当割り当てカード非表示（DB 利用可／不可とも）、および DB 利用不可時の
  /// リポジトリ層・ユーザー層双方の DB 利用不可表示（フォールバック「親を継承」なし）を実描画で検証する。
  func testRoleDetailAssignmentCardHidesForInvalidNameAndShowsDbUnavailableForBothLayers() throws {
    enableSwiftUIAccessibility()
    let l10n = LocalizationStore(language: .ja)
    let assignCardTitle = l10n.string(.settingsHarnessRoleAssignCard)
    let inheritParent = l10n.string(.settingsHarnessRoleInheritChain)
    let repoDbBanner = l10n.string(.settingsHarnessRoleDbUnavail)
    let assignDbMsg = l10n.string(.settingsHarnessRoleAssignDbUnavail)
    let assignBtnLabel = l10n.string(.settingsHarnessRoleActionAssign)

    // 1. 陽性対照: DB 利用可能 + 有効名では担当割り当てカード・親を継承・割り当てボタンが表示される。
    var openedAssign = 0
    let okNodes = try renderRoleDetailNodes(
      name: "reviewer", source: .repository, isConfigAvailable: true,
      onOpenAssignment: { openedAssign += 1 })
    let okTexts = axTexts(in: okNodes)
    XCTAssertTrue(okTexts.contains(assignCardTitle))
    XCTAssertTrue(okTexts.contains(inheritParent))
    XCTAssertFalse(okTexts.contains(assignDbMsg))
    let assignBtn = try XCTUnwrap(findButton(titled: assignBtnLabel, in: okNodes))
    XCTAssertTrue(assignBtn.performPress())
    XCTAssertEqual(openedAssign, 1)

    // 2. 不正役割名（!isValidRoleName）では DB 利用可・不可とも担当割り当てカード自体を非表示。
    for dbAvailable in [true, false] {
      let badNodes = try renderRoleDetailNodes(
        name: "BadName", source: .user, validity: .invalid, canTrust: false,
        isConfigAvailable: dbAvailable)
      let badTexts = axTexts(in: badNodes)
      XCTAssertFalse(badTexts.contains(assignCardTitle), "db=\(dbAvailable)")
      XCTAssertFalse(badTexts.contains(inheritParent), "db=\(dbAvailable)")
      XCTAssertFalse(badTexts.contains(assignDbMsg), "db=\(dbAvailable)")
      XCTAssertNil(findButton(titled: assignBtnLabel, in: badNodes), "db=\(dbAvailable)")
    }

    // 3. DB 利用不可 + リポジトリ層／ユーザー層有効名: カード見出し＋DB 不可文言（親を継承・ボタンなし）。
    let repoNodes = try renderRoleDetailNodes(
      name: "reviewer", source: .repository, isConfigAvailable: false)
    let repoTexts = axTexts(in: repoNodes)
    XCTAssertTrue(repoTexts.contains(assignCardTitle))
    XCTAssertTrue(repoTexts.contains(repoDbBanner))
    XCTAssertTrue(repoTexts.contains(assignDbMsg))
    XCTAssertFalse(repoTexts.contains(inheritParent))
    XCTAssertNil(findButton(titled: assignBtnLabel, in: repoNodes))

    let userNodes = try renderRoleDetailNodes(
      name: "reviewer", source: .user, canTrust: false, isConfigAvailable: false)
    let userTexts = axTexts(in: userNodes)
    XCTAssertTrue(userTexts.contains(assignCardTitle))
    XCTAssertEqual(
      userTexts.filter { $0 == assignDbMsg }.count, 2,
      "ユーザー層有効役割でも上部通知バナーと担当割り当てカード内の双方に DB 利用不可を表示する")
    XCTAssertFalse(userTexts.contains(inheritParent))
    XCTAssertNil(findButton(titled: assignBtnLabel, in: userNodes))
  }

  /// スキル詳細表示中に `canInsertIntoComposer` が `true → false` へ変化したとき、
  /// 「入力欄へ挿入」ボタンクリックでも挿入せず `requestRebuild` で古いボタンとヒントを最新化する。
  func testSkillDetailInsertButtonRebuildsWhenComposerBecomesUnavailable() throws {
    enableSwiftUIAccessibility()
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("card-insert-drop", git: true)
    let userRoot = try makeDir("card-insert-drop-user", git: false)
    let skillDir = userRoot.appendingPathComponent("skills/quick", isDirectory: true)
    try FileManager.default.createDirectory(at: skillDir, withIntermediateDirectories: true)
    try Data("---\nname: quick\ndescription: desc\n---\nbody\n".utf8)
      .write(to: skillDir.appendingPathComponent("SKILL.md"))

    var composerReady = true
    var insertedCount = 0
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    let ctx = HarnessSettingsContext(
      configStore: store, workspaceId: UUID(), workspaceName: "main",
      workspaceRootPath: repoDir.path, tabCwd: repoDir.path, repositoryTarget: target,
      userRoot: userRoot,
      scheduleDebounce: { _, _ in {} }, copyToClipboard: { _ in },
      canInsertIntoComposer: { composerReady },
      insertIntoComposer: { _ in
        insertedCount += 1
        return true
      })
    let l10n = LocalizationStore(language: .ja)
    let settings = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: SettingsLayer()),
      fontNames: ["Menlo"], agents: ["claude"],
      localization: l10n, harnessContext: ctx)
    let window = host(
      NSHostingView(
        rootView: PaletteCard(model: settings.render, maxHeight: 500)
          .frame(width: 560)
          .environment(\.localization, l10n)),
      size: NSSize(width: 600, height: 500))

    settings.openSubpalette(.harnessSkills)
    let ctrl = try XCTUnwrap(settings.activeSubpalette as? HarnessSkillsSubpaletteController)
    settings.render.selected = try XCTUnwrap(
      ctrl.listRows.firstIndex(of: .skill(HarnessSkillIdentity(name: "quick", source: .user))))
    settings.render.onActivate()
    flush(window)

    let beforeNodes = try accessibilityNodes(in: window)
    let insertBtn = try XCTUnwrap(
      findButton(titled: l10n.string(.settingsHarnessSkillActionInsert), in: beforeNodes))
    composerReady = false
    XCTAssertTrue(insertBtn.performPress())
    flush(window)

    XCTAssertEqual(insertedCount, 0, "転落後のボタン押下では挿入しない")
    XCTAssertEqual(settings.render.hint, l10n.string(.settingsHarnessSharedDetailHintBackOnly))
    let afterNodes = try accessibilityNodes(in: window)
    XCTAssertNil(
      findButton(titled: l10n.string(.settingsHarnessSkillActionInsert), in: afterNodes),
      "requestRebuild により古い『入力欄へ挿入』ボタンが消える")
  }
}
