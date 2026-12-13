import AppKit
import CryptoKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネス設定に関わる SwiftUI 描画・AX・レイアウト・クリック契約（TopBar 設定歯車 AX、
/// `PaletteRow` の見出し大小文字維持、長い役割名での合成プレビュー上部収まり、チーム共有詳細面の
/// 副ボタン内側余白クリックと生原本コピー）を実ウィンドウ上で守る。
extension HarnessSettingsPaletteCardTests {
  private struct AXNode {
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

  private func enableSwiftUIAccessibility() {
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

  private func accessibilityNodes(in window: NSWindow) throws -> [AXNode] {
    flush(window)
    let root = try XCTUnwrap(window.contentView)
    var result: [AXNode] = []
    var queue: [NSObject] = [root]
    var visited: Set<ObjectIdentifier> = []
    while !queue.isEmpty {
      let current = queue.removeFirst()
      guard visited.insert(ObjectIdentifier(current)).inserted else { continue }
      let node = AXNode(raw: current)
      result.append(node)
      for child in node.children {
        if let object = child as? NSObject {
          queue.append(object)
        }
      }
      if let view = current as? NSView {
        for subview in view.subviews {
          queue.append(subview)
        }
      }
    }
    return result
  }

  private func findButton(titled title: String, in nodes: [AXNode]) -> AXNode? {
    nodes.first { $0.role == .button && ($0.label == title || $0.title == title) }
  }

  /// `TopBarSettingsButton` が `MarkGlyph` の `.accessibilityHidden(true)` に隠されず AX ボタン要素として
  /// 現れ、`accessibilityPerformPress()` で `onTap` が発火する。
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

  /// `PaletteRow` の `.sectionHeader` が `CLAUDE.md` / `AGENTS.md` のファイル名大小文字を大文字化せず
  /// 元の表記のまま描画する。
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

  /// 上限長（64 文字）の役割名を選択しても、幅 560pt の合成プレビュー上部で文字数表示と「コピー」ボタンが
  /// 押し潰されず 1 行高かつカード幅内へ収まる。
  func testPromptPreviewLongRoleNameKeepsCharCountAndCopyButtonWithinCardBounds() throws {
    enableSwiftUIAccessibility()
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("card-long-role", git: true)
    let userRoot = TestScratch.caseDir.appendingPathComponent(
      "long-role-home-\(UUID().uuidString)", isDirectory: true)
    let longRoleName = String(repeating: "r", count: 64)
    let rolesDir = userRoot.appendingPathComponent("roles", isDirectory: true)
    try FileManager.default.createDirectory(at: rolesDir, withIntermediateDirectories: true)
    try Data("---\ndescription: long\n---\nbody\n".utf8).write(
      to: rolesDir.appendingPathComponent("\(longRoleName).md"))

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

  /// チーム共有ルール詳細確認面の副ボタン「信頼を取り消す」が枠内の内側余白クリックで反応し、
  /// 「原文をコピー」ボタンは Bidi・不可視文字を含んでも未加工の生原本をそのまま渡す。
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
    // 左端の内側余白（枠内 x = minX + 4pt・ラベル文字より外側）をクリックして反応することを検証する。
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

  /// 英語 UI の合成プレビュー実描画で、1 文字指示は `Applied (1 char)`、複数文字は `Applied (N chars)` と
  /// 単複形を切り替え、空本文役割では `No role body` を表示する。
  func testPromptPreviewEnglishViewShowsSingularPluralCharsAndNoRoleBody() throws {
    enableSwiftUIAccessibility()
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("card-en-plural", git: true)
    let userRoot = TestScratch.caseDir.appendingPathComponent(
      "en-plural-home-\(UUID().uuidString)", isDirectory: true)
    let rolesDir = userRoot.appendingPathComponent("roles", isDirectory: true)
    try FileManager.default.createDirectory(at: rolesDir, withIntermediateDirectories: true)
    try Data("---\ndescription: empty\n---\n\n".utf8).write(
      to: rolesDir.appendingPathComponent("blank.md"))

    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    let wsId = UUID()
    try store.setInstruction("A", scope: .global)
    try store.setInstruction("12345", scope: .workspace(wsId))

    let ctx = HarnessSettingsContext(
      configStore: store, workspaceId: wsId, workspaceName: "main",
      workspaceRootPath: repoDir.path, tabCwd: repoDir.path, repositoryTarget: target,
      effectiveHarnessDefaultAgent: .claude, userRoot: userRoot,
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
      texts.contains { $0.contains("No role body") }, "空本文役割では No role body を表示（実際: \(texts)）")
    XCTAssertFalse(
      texts.contains { $0.contains("Role body included") }, "空本文役割で Role body included を出さない")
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
