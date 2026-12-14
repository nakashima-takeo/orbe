import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネス カタログ設定の実窓 `PaletteCard` 契約——非活性カスタム行のタップ遮断、
/// `queryField` の `.onSubmitIgnoringKeyRepeat` リピート貫通遮断、スキル詳細の不可視文字警告・
/// 復号 `body` 全文コピー、および遷移直後の `Enter`/`⌫` キーリピート抑止を守る。
extension HarnessSettingsPaletteCardTests {
  private struct CatalogAXNode {
    let raw: NSObject

    var role: NSAccessibility.Role? {
      if let role = readValue(forKey: "accessibilityRole") as? NSAccessibility.Role {
        return role
      }
      return (readValue(forKey: "accessibilityRole") as? String).map(NSAccessibility.Role.init)
    }

    var label: String? { readValue(forKey: "accessibilityLabel") as? String }
    var title: String? { readValue(forKey: "accessibilityTitle") as? String }
    var stringValue: String? { readValue(forKey: "accessibilityValue") as? String }
    var frame: NSRect { (readValue(forKey: "accessibilityFrame") as? NSValue)?.rectValue ?? .zero }
    var children: [Any] { (readValue(forKey: "accessibilityChildren") as? [Any]) ?? [] }

    func performPress() -> Bool {
      (raw as AnyObject).accessibilityPerformPress?() == true
    }

    private func readValue(forKey key: String) -> Any? {
      guard raw.responds(to: NSSelectorFromString(key)) else { return nil }
      return raw.value(forKey: key)
    }
  }

  private func enableCatalogAX() {
    let selector = NSSelectorFromString("setAccessibilityEnhancedUserInterface:")
    guard NSApp.responds(to: selector) else { return }
    let previous = (NSApp.value(forKey: "accessibilityEnhancedUserInterface") as? Bool) ?? false
    NSApp.setValue(true, forKey: "accessibilityEnhancedUserInterface")
    addTeardownBlock {
      MainActor.assumeIsolated {
        NSApp.setValue(previous, forKey: "accessibilityEnhancedUserInterface")
      }
    }
  }

  private func catalogAXNodes(in window: NSWindow) throws -> [CatalogAXNode] {
    flush(window)
    let root = try XCTUnwrap(window.contentView)
    var result: [CatalogAXNode] = []
    var queue: [NSObject] = [root]
    var visited: Set<ObjectIdentifier> = []
    while !queue.isEmpty {
      let current = queue.removeFirst()
      guard visited.insert(ObjectIdentifier(current)).inserted else { continue }
      let node = CatalogAXNode(raw: current)
      result.append(node)
      for child in node.children {
        if let object = child as? NSObject { queue.append(object) }
      }
      if let view = current as? NSView {
        for subview in view.subviews { queue.append(subview) }
      }
    }
    return result
  }

  /// 実窓 `PaletteCard` の `customContent` 行で、`enabled == false` の行への実マウスクリックが
  /// `onTapRow` を一切呼ばず遮断される一方、`enabled == true` の行は正常に反応することを検証する。
  func testPaletteCardBlocksDisabledCustomRowTapAndAllowsEnabledCustomRowTap() throws {
    enableCatalogAX()
    let model = PaletteModel()
    model.fieldVisible = false
    var tappedIndices: [Int] = []
    model.onTapRow = { tappedIndices.append($0) }
    model.rows = [
      PaletteModel.RowItem(
        label: "disabled-custom", enabled: false,
        customContent: AnyView(
          HarnessCatalogRowContent(leading: nil, title: "DISABLED_CUSTOM_ROW", showsChevron: true)
        )),
      PaletteModel.RowItem(
        label: "enabled-custom", enabled: true,
        customContent: AnyView(
          HarnessCatalogRowContent(leading: nil, title: "ENABLED_CUSTOM_ROW", showsChevron: true)
        )),
    ]

    let window = mount(model)
    placeOffscreen(window)
    let nodes = try catalogAXNodes(in: window)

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
    enableCatalogAX()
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

    let nodes = try catalogAXNodes(in: detailWin)
    let texts = nodes.compactMap { $0.stringValue ?? $0.title }
    XCTAssertTrue(
      texts.contains(l10n.string(.settingsHarnessCatHiddenWarn)),
      "不可視文字警告バナーが表示される")
    let copyButton = try XCTUnwrap(
      nodes.first {
        $0.role == .button
          && ($0.label == l10n.string(.settingsHarnessSharedCopyRaw)
            || $0.title == l10n.string(.settingsHarnessSharedCopyRaw))
      })
    XCTAssertTrue(copyButton.performPress())
    XCTAssertEqual(copied, [try XCTUnwrap(entry.body)], "原文をコピーは復号済み body 全文を渡す")
    XCTAssertTrue(copied[0].contains("\u{202E}"))
  }
}
