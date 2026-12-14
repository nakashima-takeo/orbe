import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネス カタログ設定の実窓 `PaletteCard` 契約——非活性カスタム行のタップ遮断、
/// `queryField` の `.onSubmitIgnoringKeyRepeat` リピート貫通遮断、スキル詳細の不可視文字警告・
/// 復号 `body` 全文コピー、および遷移直後の `Enter`/`⌫` キーリピート抑止を守る。
extension HarnessSettingsPaletteCardTests {
  /// 実窓 `PaletteCard` の `customContent` 行で、`enabled == false` の行への実マウスクリックが
  /// `onTapRow` を一切呼ばず遮断される一方、`enabled == true` の行は正常に反応することを検証する。
  func testPaletteCardBlocksDisabledCustomRowTapAndAllowsEnabledCustomRowTap() throws {
    enableSwiftUIAccessibility()
    let model = PaletteModel()
    model.fieldVisible = false
    var tappedIndices: [Int] = []
    model.onTapRow = { tappedIndices.append($0) }
    model.rows = [
      PaletteModel.RowItem(
        label: "disabled-custom", enabled: false,
        customContent: AnyView(
          HarnessCatalogRowContent(
            leading: nil, title: "DISABLED_CUSTOM_ROW", showsChevron: true, isEnabled: false)
        )),
      PaletteModel.RowItem(
        label: "enabled-custom", enabled: true,
        customContent: AnyView(
          HarnessCatalogRowContent(leading: nil, title: "ENABLED_CUSTOM_ROW", showsChevron: true)
        )),
    ]

    let window = mount(model)
    placeOffscreen(window)
    let nodes = try accessibilityNodes(in: window)

    let disabledText = try XCTUnwrap(
      nodes.first { $0.stringValue == "DISABLED_CUSTOM_ROW" || $0.title == "DISABLED_CUSTOM_ROW" })
    let enabledText = try XCTUnwrap(
      nodes.first { $0.stringValue == "ENABLED_CUSTOM_ROW" || $0.title == "ENABLED_CUSTOM_ROW" })

    let disabledPt = window.convertPoint(
      fromScreen: NSPoint(x: disabledText.frame.midX, y: disabledText.frame.midY))
    click(disabledPt, in: window)
    XCTAssertTrue(tappedIndices.isEmpty, "非活性カスタム行の実クリックでは onTapRow を呼ばない")

    let enabledPt = window.convertPoint(
      fromScreen: NSPoint(x: enabledText.frame.midX, y: enabledText.frame.midY))
    click(enabledPt, in: window)
    XCTAssertEqual(tappedIndices, [1], "対: 活性カスタム行の実クリックでは onTapRow が発火する")
  }

  /// 実窓 `PaletteCard` の `queryField`（モデル選択面）でリピート `Enter`（`.repeat`）による
  /// 誤確定を `.onSubmitIgnoringKeyRepeat` が遮断し、通常の `Enter` でのみ保存されることを検証する。
  func testPaletteCardQueryFieldSuppressesRepeatReturnOnModelPicker() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("card-model-repeat", git: true)
    let rolesDir = repoDir.appendingPathComponent(".orbe/roles", isDirectory: true)
    try FileManager.default.createDirectory(at: rolesDir, withIntermediateDirectories: true)
    try Data("---\ndescription: rev\n---\nbody\n".utf8)
      .write(to: rolesDir.appendingPathComponent("reviewer.md"))
    try store.setRoleAssignment(
      HarnessRoleAssignment(kind: .claude, model: nil), for: "reviewer", scope: .global)

    let fx = try makePalette(store: store, dir: repoDir)
    let settings = fx.settings
    let window = fx.window

    settings.openSubpalette(.harnessRoles)
    settings.render.onTapSegment(1)
    let roleCtrl = try XCTUnwrap(settings.activeSubpalette as? HarnessRolesSubpaletteController)
    settings.render.selected = try XCTUnwrap(
      roleCtrl.assignmentListRows.firstIndex(of: .roleName("reviewer")))
    settings.render.onActivate()
    settings.render.selected = try XCTUnwrap(roleCtrl.assignmentEditRows.firstIndex(of: .model))
    settings.render.onActivate()
    flush(window)
    awaitFieldFocus(window)

    settings.render.query = "claude-repeat-guard"
    settings.render.onQueryChange()
    flush(window)

    // リピート Enter は queryField の .onSubmitIgnoringKeyRepeat で遮断され保存しない。
    send(36, "\r", repeating: true, to: window)
    XCTAssertNil(
      store.roleAssignment(for: "reviewer", scope: .global)?.model,
      "queryField のリピート Enter ではモデルを確定保存しない")
    if case .assignmentModelPicker = roleCtrl.page {
    } else {
      XCTFail("リピート Enter 後はモデル選択面に留まるはず")
    }

    // 対: 通常の Enter では確定保存され割り当て編集面へ戻る。
    send(36, "\r", repeating: false, to: window)
    XCTAssertEqual(
      store.roleAssignment(for: "reviewer", scope: .global)?.model, "claude-repeat-guard",
      "通常 Enter で自由入力モデルを保存する")
    if case .assignment = roleCtrl.page {
    } else {
      XCTFail("保存後は割り当て編集面へ戻るはず")
    }
  }

  /// スキル詳細面の実窓キーリピート抑止（遷移直後の `Enter`・信頼直後の `⌫`）と、
  /// 不可視文字警告バナー表示・復号 `body` 全文コピーを実描画で検証する。
  func testSkillDetailSuppressesRepeatKeysAndCopiesRawBodyWithHiddenWarning() throws {
    enableSwiftUIAccessibility()
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("card-skill-detail", git: true)
    let rawBody = "手順1\u{202E}hidden\u{E0041}\n手順2"
    let skillDir = repoDir.appendingPathComponent(".orbe/skills/check", isDirectory: true)
    try FileManager.default.createDirectory(at: skillDir, withIntermediateDirectories: true)
    try Data("---\nname: check\ndescription: 説明\n---\n\(rawBody)\n".utf8)
      .write(to: skillDir.appendingPathComponent("SKILL.md"))

    var copied: [String] = []
    let fx = try makePalette(store: store, dir: repoDir, copyToClipboard: { copied.append($0) })
    let settings = fx.settings
    let window = fx.window
    let scope = try XCTUnwrap(fx.context.repositoryTarget?.scope)

    settings.openSubpalette(.harnessSkills)
    flush(window)
    let ctrl = try XCTUnwrap(settings.activeSubpalette as? HarnessSkillsSubpaletteController)
    let id = HarnessSkillIdentity(name: "check", source: .repository)
    settings.render.selected = try XCTUnwrap(ctrl.listRows.firstIndex(of: .skill(id)))
    flush(window)

    // 通常 Enter で詳細へ遷移 → 直後のリピート Enter では誤信頼しない → 通常 Enter で信頼。
    send(36, "\r", to: window)
    XCTAssertEqual(ctrl.page, .detail(id))
    send(36, "\r", repeating: true, to: window)
    XCTAssertNil(store.trustedDigest(scope: scope, kind: .skill, name: "check"))
    send(36, "\r", to: window)
    XCTAssertNotNil(store.trustedDigest(scope: scope, kind: .skill, name: "check"))

    // 信頼直後のリピート ⌫ では誤取消せず、通常 ⌫ で取消される。
    send(51, "\u{7F}", repeating: true, to: window)
    XCTAssertNotNil(store.trustedDigest(scope: scope, kind: .skill, name: "check"))
    send(51, "\u{7F}", to: window)
    XCTAssertNil(store.trustedDigest(scope: scope, kind: .skill, name: "check"))

    // 実描画した HarnessSkillDetailView で警告バナー表示と復号 body 全文コピーを検証。
    let entry = try XCTUnwrap(ctrl.catalog.full.skills.first { $0.identity == id })
    let detailModel = HarnessSkillDetailModel(
      entry: entry, trustedDigest: nil, isConfigAvailable: true,
      canInsertIntoComposer: false, errorMessage: nil)
    let l10n = LocalizationStore(language: .ja)
    let detailView = HarnessSkillDetailView(
      model: detailModel, onTrust: {}, onInsert: {}, onRevoke: {},
      onCopyRawText: { copied.append($0) }
    )
    .frame(width: 520)
    .environment(\.localization, l10n)
    let detailWin = host(NSHostingView(rootView: detailView), size: NSSize(width: 520, height: 500))

    let nodes = try accessibilityNodes(in: detailWin)
    let texts = nodes.compactMap { $0.stringValue ?? $0.title }
    XCTAssertTrue(
      texts.contains(l10n.string(.settingsHarnessCatHiddenWarn)),
      "不可視文字警告バナーが表示される")
    let copyButton = try XCTUnwrap(
      findButton(titled: l10n.string(.settingsHarnessSharedCopyRaw), in: nodes))
    XCTAssertTrue(copyButton.performPress())
    XCTAssertEqual(copied, [try XCTUnwrap(entry.body)], "原文をコピーは復号済み body 全文を渡す")
    XCTAssertTrue(copied[0].contains("\u{202E}"))
  }

  private func measureGreenProbeSignal(in model: PaletteModel) throws -> CGFloat {
    let dark = NSAppearance(named: .darkAqua)
    let card = PaletteCard(model: model, maxHeight: 140)
      .frame(width: 240)
      .background(Color.black)
    let view = NSHostingView(rootView: card)
    view.frame = NSRect(x: 0, y: 0, width: 240, height: 140)
    view.appearance = dark
    let window = host(view, size: view.frame.size)
    window.appearance = dark
    flush(window)
    let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    var maxSignal: CGFloat = 0
    for y in stride(from: 0, to: rep.pixelsHigh, by: 3) {
      for x in stride(from: 0, to: rep.pixelsWide, by: 3) {
        guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
        maxSignal = max(maxSignal, c.greenComponent - c.redComponent)
      }
    }
    return maxSignal
  }

  /// `PaletteCard` の `enabled: false, dimmed: false` カスタム行（`UpdateVersionRow` 相当）で
  /// 一律減光退行が起きず、`HarnessCatalogRowContent(isEnabled: false)` の非活性役割行では
  /// 減光契約を満たすことを実描画で検証する。
  func testPaletteCardPreservesDisabledInfoRowOpacityAndDimsDisabledHarnessRoleRow() throws {
    let greenSwatch = Color(nsColor: NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
    func makeCustomModel(enabled: Bool, content: AnyView) -> PaletteModel {
      let model = PaletteModel()
      model.fieldVisible = false
      model.rows = [
        PaletteModel.RowItem(
          label: "probe", enabled: enabled, dimmed: false, customContent: content),
        PaletteModel.RowItem(label: "selected-anchor", enabled: true),
      ]
      model.selected = 1
      return model
    }

    // 1. UpdateVersionRow 相当（enabled: false, dimmed: false）は enabled: true と同輝度で減光しない。
    let infoProbe = AnyView(Rectangle().fill(greenSwatch).frame(width: 44, height: 16))
    let enabledInfoSignal = try measureGreenProbeSignal(
      in: makeCustomModel(enabled: true, content: infoProbe))
    let disabledInfoSignal = try measureGreenProbeSignal(
      in: makeCustomModel(enabled: false, content: infoProbe))
    XCTAssertGreaterThan(enabledInfoSignal, 0.35, "前提: 純緑プローブが描画される")
    XCTAssertEqual(
      disabledInfoSignal, enabledInfoSignal, accuracy: 0.02,
      "PaletteCard は enabled: false, dimmed: false のカスタム行を減光しない")

    // 実 Update サブパレットのバージョン行も enabled == false && dimmed == false の契約を保つ。
    let updatePalette = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: SettingsLayer()),
      fontNames: ["Menlo"], agents: ["claude"],
      localization: LocalizationStore(language: .ja),
      update: UpdateState(currentVersion: "1.0.0"))
    updatePalette.rebuildUpdate()
    XCTAssertFalse(updatePalette.render.rows[1].enabled)
    XCTAssertFalse(updatePalette.render.rows[1].dimmed)

    // 2. HarnessCatalogRowContent(isEnabled: false) の非活性ハーネス役割行は明確に減光する。
    let activeRoleContent = AnyView(
      HarnessCatalogRowContent(
        leading: AnyView(Rectangle().fill(greenSwatch).frame(width: 12, height: 12)),
        title: "ROLE_ACTIVE", showsChevron: false, isEnabled: true))
    let disabledRoleContent = AnyView(
      HarnessCatalogRowContent(
        leading: AnyView(Rectangle().fill(greenSwatch).frame(width: 12, height: 12)),
        title: "ROLE_DISABLED", showsChevron: false, isEnabled: false))
    let activeRoleSignal = try measureGreenProbeSignal(
      in: makeCustomModel(enabled: true, content: activeRoleContent))
    let disabledRoleSignal = try measureGreenProbeSignal(
      in: makeCustomModel(enabled: false, content: disabledRoleContent))
    XCTAssertGreaterThan(activeRoleSignal, 0.35)
    XCTAssertLessThan(
      disabledRoleSignal, activeRoleSignal * 0.65,
      "HarnessCatalogRowContent(isEnabled: false) は Theme.Opacity.disabled 相当へ減光する")
  }

  private func assertHeaderLayoutForAttack(
    label: String, rawDescription: String, l10n: LocalizationStore
  ) throws {
    let entry = HarnessSkillCatalogEntry(
      identity: HarnessSkillIdentity(name: "check", source: .repository),
      directoryPath: "/tmp/check", filePath: "/tmp/check/SKILL.md",
      description: rawDescription, body: "本文",
      digestSHA256: String(repeating: "a", count: 64),
      trustState: .untrusted, untrustedReason: .notRecorded, validity: .valid,
      diagnostics: [], isActive: false, canTrust: true, overrideStatus: .none)
    let detailModel = HarnessSkillDetailModel(
      entry: entry, trustedDigest: nil, isConfigAvailable: true,
      canInsertIntoComposer: false, errorMessage: nil)
    let desc = try XCTUnwrap(detailModel.descriptionDisplay)
    XCTAssertTrue(desc.needsEffectivePreview, "\(label): 実効プレビュー表示対象")

    let paletteModel = PaletteModel()
    paletteModel.fieldVisible = false
    paletteModel.breadcrumb = "/check"
    paletteModel.hint = l10n.string(.settingsHarnessSharedDetailHintTrustOnly)
    paletteModel.customBodyFocusesCard = true
    paletteModel.customBody = AnyView(
      HarnessSkillDetailView(
        model: detailModel, onTrust: {}, onInsert: {}, onRevoke: {}, onCopyRawText: { _ in }))

    let (window, nodes) = try renderCardAXNodes(model: paletteModel, maxHeight: 500, l10n: l10n)
    let effTitle = try XCTUnwrap(
      findTextNode(l10n.string(.settingsHarnessCatEffectiveDescTitle), in: nodes))
    let effText = try XCTUnwrap(findTextNode(desc.effectivePreview.text, in: nodes))
    let rawHit = try XCTUnwrap(findTextNode(desc.rawPreview.text, in: nodes))
    let pathHit = try XCTUnwrap(findTextNode("/tmp/check", in: nodes))

    for warnKey: L10nKey in [
      desc.hasHiddenCharacters ? .settingsHarnessCatHiddenWarn : nil,
      desc.rawPreview.truncated ? .settingsHarnessCatDescTruncWarn : nil,
    ].compactMap({ $0 }) {
      let warn = try XCTUnwrap(findTextNode(l10n.string(warnKey), in: nodes))
      XCTAssertGreaterThanOrEqual(warn.node.frame.minY, window.frame.minY - 1, "\(label): 警告可視")
      XCTAssertGreaterThanOrEqual(
        warn.node.frame.minY, effTitle.node.frame.maxY - 2, "\(label): 警告が実効説明より上")
      XCTAssertLessThan(warn.index, rawHit.index, "\(label): AX 順序で警告が原文より前")
    }

    XCTAssertGreaterThanOrEqual(effTitle.node.frame.minY, window.frame.minY - 1, "\(label): 可視域内")
    XCTAssertLessThanOrEqual(effTitle.node.frame.maxY, window.frame.maxY + 1, "\(label): 窓上端以内")
    XCTAssertGreaterThanOrEqual(effText.node.frame.minY, window.frame.minY - 1, "\(label): 実効可視")
    XCTAssertGreaterThanOrEqual(
      effText.node.frame.minY, rawHit.node.frame.maxY - 2, "\(label): 実効説明が原文より上")
    XCTAssertLessThan(effTitle.index, rawHit.index, "\(label): AX 順序で実効説明が原文より前")

    XCTAssertGreaterThan(rawHit.node.frame.height, 0, "\(label): 原文プレビュー高が正")
    XCTAssertLessThan(rawHit.node.frame.height, 120, "\(label): 原文プレビューが 5 行相当へ有界化")
    XCTAssertGreaterThanOrEqual(
      pathHit.node.frame.minY, window.frame.minY - 1, "\(label): 直下のパスが押し出されない")
  }

  /// `HarnessCatalogDetailHeader` の実描画（有限高さ `PaletteCard`）で、`\n * 400`・`\t * 1,024`・
  /// 不可視文字＋改行洪水に対し警告バナーと実効説明カードが原文プレビューより上（初期ビューポート内）に
  /// 配置され、原文プレビュー縦高が 5 行相当へ有界化されることを検証する。
  func testDetailHeaderPlacesWarningsAndEffectiveDescriptionAboveBoundedRawPreview() throws {
    enableSwiftUIAccessibility()
    let l10n = LocalizationStore(language: .ja)
    try assertHeaderLayoutForAttack(
      label: "newline-400", rawDescription: String(repeating: "\n", count: 400) + "INJECT",
      l10n: l10n)
    try assertHeaderLayoutForAttack(
      label: "tab-1024", rawDescription: String(repeating: "\t", count: 1_024) + "INJECT",
      l10n: l10n)
    try assertHeaderLayoutForAttack(
      label: "zwsp-newline-400",
      rawDescription: "\u{200B}" + String(repeating: "\n", count: 400) + "INJECT", l10n: l10n)
  }

  /// 乖離時の説明文原文プレビューが初期 5 行表示から画面内トグルで展開・折りたたみでき、
  /// `resetKey` 変化で折りたたみに戻り、通常説明文ではトグルを出さないことを実描画で検証する。
  func testDetailHeaderRawDescriptionToggleExpandsCollapsesAndResetsOnKeyChange() throws {
    enableSwiftUIAccessibility()
    let l10n = LocalizationStore(language: .ja)
    let expandTitle = l10n.string(.settingsHarnessCatDescExpandRaw)
    let collapseTitle = l10n.string(.settingsHarnessCatDescCollapseRaw)
    let rawDesc =
      (1...5).map { "line\($0)" }.joined(separator: "\n")
      + "\n\u{E0001}hidden\n"
      + (7...14).map { "line\($0)" }.joined(separator: "\n")
    let display = HarnessCatalogDescriptionDisplay(raw: rawDesc)
    XCTAssertTrue(display.needsEffectivePreview)
    XCTAssertTrue(display.rawPreview.text.contains("\\u{E0001}"))

    func makeBody(description: String, resetKey: String) -> AnyView {
      AnyView(
        HarnessCatalogDetailHeader(
          title: "/check", source: .repository, badge: .untrusted,
          descriptionDisplay: HarnessCatalogDescriptionDisplay(raw: description),
          path: "/tmp/check", resetKey: resetKey, onCopyRawText: { _ in }
        )
        .padding(Theme.Space.bar))
    }

    let model = PaletteModel()
    model.fieldVisible = false
    model.breadcrumb = "/check"
    model.customBodyFocusesCard = true
    model.customBody = makeBody(description: rawDesc, resetKey: "repo:check:a")
    let (window, initialNodes) = try renderCardAXNodes(model: model, maxHeight: 500, l10n: l10n)

    let collapsedHeight = try XCTUnwrap(
      findTextNode(display.rawPreview.text, in: initialNodes)?.node.frame.height)
    XCTAssertGreaterThan(collapsedHeight, 0)
    XCTAssertLessThan(collapsedHeight, 120, "初期状態は 5 行相当へ有界化")
    let expandBtn = try XCTUnwrap(findButton(titled: expandTitle, in: initialNodes))
    XCTAssertNil(findButton(titled: collapseTitle, in: initialNodes))

    XCTAssertTrue(expandBtn.performPress())
    let expandedNodes = try accessibilityNodes(in: window)
    let expandedHeight = try XCTUnwrap(
      findTextNode(display.rawPreview.text, in: expandedNodes)?.node.frame.height)
    XCTAssertGreaterThan(expandedHeight, collapsedHeight * 2, "展開後は 5 行上限を外れ全量表示へ伸びる")
    let collapseBtn = try XCTUnwrap(findButton(titled: collapseTitle, in: expandedNodes))
    XCTAssertNil(findButton(titled: expandTitle, in: expandedNodes))

    XCTAssertTrue(collapseBtn.performPress())
    let recollapsedNodes = try accessibilityNodes(in: window)
    let recollapsedHeight = try XCTUnwrap(
      findTextNode(display.rawPreview.text, in: recollapsedNodes)?.node.frame.height)
    XCTAssertEqual(recollapsedHeight, collapsedHeight, accuracy: 1.0, "折りたたみ後は初期 5 行高へ戻る")
    let expandAgain = try XCTUnwrap(findButton(titled: expandTitle, in: recollapsedNodes))

    XCTAssertTrue(expandAgain.performPress())
    model.customBody = makeBody(description: rawDesc, resetKey: "repo:check:a")
    XCTAssertNotNil(
      findButton(titled: collapseTitle, in: try accessibilityNodes(in: window)),
      "同一 resetKey の再投影では展開状態を維持する")
    model.customBody = makeBody(description: rawDesc, resetKey: "repo:check:b")
    let resetNodes = try accessibilityNodes(in: window)
    let resetHeight = try XCTUnwrap(
      findTextNode(display.rawPreview.text, in: resetNodes)?.node.frame.height)
    XCTAssertEqual(resetHeight, collapsedHeight, accuracy: 1.0, "resetKey 変化で初期 5 行表示へ戻る")
    XCTAssertNotNil(findButton(titled: expandTitle, in: resetNodes))

    model.customBody = makeBody(description: "通常の説明", resetKey: "repo:check:c")
    let normalNodes = try accessibilityNodes(in: window)
    XCTAssertNil(findButton(titled: expandTitle, in: normalNodes))
    XCTAssertNil(findButton(titled: collapseTitle, in: normalNodes))
  }
}
