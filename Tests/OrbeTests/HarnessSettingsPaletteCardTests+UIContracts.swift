import AppKit
import CryptoKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension HarnessSettingsPaletteCardTests {
  func testTopBarSettingsButtonExposesAccessibleButtonAndPerformsPress() throws {
    enableSwiftUIAccessibility()
    var tapped = 0
    let tooltip = L10n.string(.chromeSettingsTooltip, .ja)
    let view = TopBarSettingsButton(tooltip: tooltip, windowIsMain: true) { tapped += 1 }
    let window = host(NSHostingView(rootView: view), size: NSSize(width: 80, height: 40))

    let nodes = try accessibilityNodes(in: window)
    let button = try XCTUnwrap(
      findButton(titled: tooltip, in: nodes),
      "TopBarSettingsButton が AX ツリーにボタン要素として露出する")
    XCTAssertTrue(button.performPress(), "AXPress でアクションが発火する")
    XCTAssertEqual(tapped, 1)
  }

  func testPaletteRowSectionHeaderPreservesSharedRuleFilenameCase() throws {
    enableSwiftUIAccessibility()
    let view = VStack(spacing: 0) {
      PaletteRow(title: "CLAUDE.md", showsChevron: false, kind: .sectionHeader(isFirst: true))
      PaletteRow(title: "AGENTS.md", showsChevron: false, kind: .sectionHeader(isFirst: false))
    }
    .frame(width: 480)
    let window = host(NSHostingView(rootView: view), size: NSSize(width: 500, height: 120))

    let texts = try accessibilityNodes(in: window).compactMap { $0.stringValue ?? $0.title }
    XCTAssertTrue(texts.contains("CLAUDE.md"), "CLAUDE.md が大文字化されず保持される（実際: \(texts)）")
    XCTAssertTrue(texts.contains("AGENTS.md"), "AGENTS.md が大文字化されず保持される（実際: \(texts)）")
    XCTAssertFalse(texts.contains("CLAUDE.MD"), "CLAUDE.MD へ強制変換されない")
    XCTAssertFalse(texts.contains("AGENTS.MD"), "AGENTS.MD へ強制変換されない")
  }

  func testPromptPreviewLongRoleNameKeepsCharCountAndCopyButtonWithinCardBounds() throws {
    enableSwiftUIAccessibility()
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("card-long-role", git: true)
    let userRoot = TestScratch.caseDir.appendingPathComponent(
      "long-role-home-\(UUID().uuidString)", isDirectory: true)
    let longRoleName = String(repeating: "r", count: 64)
    try FileManager.default.createDirectory(at: userRoot, withIntermediateDirectories: true)
    try Data(#"{"\#(longRoleName)": {"description": "long", "instructions": "body"}}"#.utf8)
      .write(to: userRoot.appendingPathComponent("roles.json"))

    let fx = try makePalette(store: store, dir: repoDir, userRoot: userRoot)
    let l10n = LocalizationStore(language: .ja)
    let cardView = PaletteCard(model: fx.settings.render, maxHeight: 500)
      .frame(width: 560)
      .environment(\.localization, l10n)
    let window = host(NSHostingView(rootView: cardView), size: NSSize(width: 560, height: 500))

    fx.settings.openSubpalette(.harnessPromptPreview)
    let ctrl = try XCTUnwrap(
      fx.settings.activeSubpalette as? HarnessPromptPreviewSubpaletteController)
    ctrl.previewModel.selectTarget(.role(.init(name: longRoleName, source: .user)))

    let nodes = try accessibilityNodes(in: window)
    let copyButton = try XCTUnwrap(
      findButton(titled: l10n.string(.settingsHarnessPreviewCopy), in: nodes),
      "合成プレビュー上部にコピーボタンが露出する")
    let copyFrame = copyButton.frame
    XCTAssertGreaterThan(copyFrame.width, 10, "コピーボタンが幅 0pt に押し潰されない")
    XCTAssertLessThan(copyFrame.height, 30, "コピーボタンが複数行に縦折り返しされない")
    XCTAssertLessThanOrEqual(
      copyFrame.maxX, window.frame.maxX + 0.5, "コピーボタンがカード右端の外へ見切れない")

    let expectedCount = l10n.plural(
      ctrl.previewModel.totalCharacterCount,
      one: .settingsHarnessPreviewCharCountOne,
      other: .settingsHarnessPreviewCharCountOther)
    let countText = try XCTUnwrap(
      nodes.first { $0.stringValue == expectedCount }, "文字数表示が露出する")
    let countFrame = countText.frame
    XCTAssertGreaterThan(countFrame.width, 10, "文字数表示が押し潰されない")
    XCTAssertLessThan(countFrame.height, 30, "文字数表示が 1 行に収まる")
    XCTAssertLessThanOrEqual(countFrame.maxX, copyFrame.minX + 1.0, "文字数表示がコピーボタンと重ならない")
  }

  func testSharedRuleDetailSecondaryButtonPaddingClickAndCopyRawContent() throws {
    enableSwiftUIAccessibility()
    let rawContent = "\u{202E}hidden\u{E0041}\nrule-body"
    let digest = SHA256.hash(data: Data(rawContent.utf8))
      .map { String(format: "%02x", $0) }.joined()
    let entry = HarnessSharedInstructionEntry(
      file: .claudeMd, filePath: "/tmp/repo/CLAUDE.md", policies: [:],
      status: .loaded(
        content: rawContent, digestSHA256: digest, trustState: .untrusted,
        untrustedReason: .digestChanged),
      canTrust: true)
    let model = HarnessSharedRuleDetailModel(
      entry: entry, trustedDigest: String(repeating: "b", count: 64),
      isConfigAvailable: true, errorMessage: nil)

    var revokeCount = 0
    var copied: [String] = []
    let l10n = LocalizationStore(language: .ja)
    let view = HarnessSharedRuleDetailView(
      model: model, onTrust: {}, onRevoke: { revokeCount += 1 },
      onCopyRawContent: { copied.append($0) }
    )
    .frame(width: 520)
    .environment(\.localization, l10n)
    let window = host(NSHostingView(rootView: view), size: NSSize(width: 520, height: 500))
    placeOffscreen(window)

    let nodes = try accessibilityNodes(in: window)
    let revokeButton = try XCTUnwrap(
      findButton(titled: l10n.string(.settingsHarnessSharedActionRevoke), in: nodes),
      "信頼を取り消すボタンが露出する")
    let revokeScreenFrame = revokeButton.frame
    let innerEdgeScreenPoint = NSPoint(x: revokeScreenFrame.minX + 4, y: revokeScreenFrame.midY)
    let innerEdgeWindowPoint = window.convertPoint(fromScreen: innerEdgeScreenPoint)
    click(innerEdgeWindowPoint, in: window)
    XCTAssertEqual(revokeCount, 1, "副ボタンの内側余白クリックで信頼取消が発火する")

    let copyButton = try XCTUnwrap(
      findButton(titled: l10n.string(.settingsHarnessSharedCopyRaw), in: nodes),
      "原文をコピーボタンが露出する")
    XCTAssertTrue(copyButton.performPress())
    XCTAssertEqual(copied, [rawContent], "原文をコピーはエスケープ前の生原本をそのまま渡す")
    XCTAssertEqual(model.contentPreview?.containsHiddenCharacters, true)
    XCTAssertTrue(model.contentPreview?.text.contains("\\u{202E}") == true)
  }

  func testStandaloneOverviewReturnsToTopAfterScrolledTrustPage() throws {
    let env = try HarnessPluginsTestEnv.make { _, orbe in
      for index in 0..<20 {
        try ExtensionCatalogFixture.skill(in: orbe, "skill-\(index)")
      }
    }
    defer { env.store.close() }
    let window = mount(env.palette.render)
    env.palette.openSubpalette(.harnessStandalone)
    env.palette.render.onActivate()
    flush(window)

    let readingPosition: CGFloat = 200
    let trustPage = try XCTUnwrap(firstScrollView(in: window.contentView))
    trustPage.contentView.scroll(to: NSPoint(x: 0, y: readingPosition))
    trustPage.reflectScrolledClipView(trustPage.contentView)
    env.palette.render.onActivate()
    flush(window)
    XCTAssertTrue(env.isTrusted)
    XCTAssertEqual(
      firstScrollView(in: window.contentView)?.documentVisibleRect.minY ?? 0, readingPosition,
      accuracy: 1, "前提: 信頼した後も読んでいた位置に留まる")

    env.palette.render.onEscape()
    pumpMain(
      until: { firstScrollView(in: window.contentView)?.documentVisibleRect.minY == 0 },
      "概要を先頭から表示する")
    let overview = try XCTUnwrap(firstScrollView(in: window.contentView))
    XCTAssertGreaterThan(
      overview.documentView?.frame.height ?? 0,
      overview.documentVisibleRect.height + readingPosition, "前提: 概要も読んでいた位置までスクロールできる長さがある")
  }

  private func firstScrollView(in root: NSView?) -> NSScrollView? {
    guard let root else { return nil }
    if let scroll = root as? NSScrollView { return scroll }
    return root.subviews.lazy.compactMap { self.firstScrollView(in: $0) }.first
  }

  func testPromptPreviewEnglishViewShowsSingularPluralCharsAndNoRoleBody() throws {
    enableSwiftUIAccessibility()
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("card-en-plural", git: true)
    let userRoot = TestScratch.caseDir.appendingPathComponent(
      "en-plural-home-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: userRoot, withIntermediateDirectories: true)
    try Data(#"{"blank": {"description": "empty"}}"#.utf8)
      .write(to: userRoot.appendingPathComponent("roles.json"))

    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    let wsId = UUID()
    try store.setInstruction("A", scope: .global)
    try store.setInstruction("12345", scope: .workspace(wsId))

    let ctx = HarnessSettingsContext(
      configStore: store, workspaceId: wsId, workspaceName: "main",
      repositoryTarget: target,
      userRoot: userRoot,
      scheduleDebounce: { _, _ in {} }, copyToClipboard: { _ in })
    let model = HarnessPromptPreviewModel(context: ctx)
    model.selectTarget(.role(.init(name: "blank", source: .user)))

    let en = LocalizationStore(language: .en)
    let view = HarnessPromptPreviewView(model: model)
      .frame(width: 520)
      .environment(\.localization, en)
    let window = host(NSHostingView(rootView: view), size: NSSize(width: 520, height: 500))

    let texts = try accessibilityNodes(in: window).compactMap { $0.stringValue ?? $0.title }
    XCTAssertTrue(texts.contains("Applied (1 char)"), "1 文字指示は単数形 char を表示（実際: \(texts)）")
    XCTAssertFalse(texts.contains("Applied (1 chars)"), "1 文字指示で複数形 chars を出さない")
    XCTAssertTrue(texts.contains("Applied (5 chars)"), "複数文字指示は複数形 chars を表示")
    XCTAssertTrue(
      texts.contains { $0.contains("No role instructions") },
      "指示が空の役割では No role instructions を表示（実際: \(texts)）")
    XCTAssertFalse(
      texts.contains { $0.contains("Role instructions included") },
      "指示が空の役割で Role instructions included を出さない")
    XCTAssertEqual(
      en.plural(
        1, one: .settingsHarnessPreviewCharCountOne, other: .settingsHarnessPreviewCharCountOther),
      "1 char")
    XCTAssertEqual(
      en.plural(
        2, one: .settingsHarnessPreviewCharCountOne, other: .settingsHarnessPreviewCharCountOther),
      "2 chars")
  }
}
