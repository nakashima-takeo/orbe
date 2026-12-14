import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// ACP アダプタ関連 SwiftUI ビューの表示優先順位・プレビュー可視化契約を実 `NSHostingView` ＋ AX ツリーで守る:
/// - `HarnessAdapterListRowView` の状態優先順位（進行中 → エラー → 更新／最新 → 未導入）
/// - `HarnessAdapterCommandEditorView` の 64 文字超全文表示と不可視文字 `\u{XXXX}` 可視化＋警告バナー
///
/// 壊れると何が起きるか: `node` 欠落や更新失敗の異常行が一覧で「最新」／「更新」と誤表示されて見落とされる、
/// または 65 文字以上のカスタムコマンドが無言切断され Bidi/Tag 文字混入の警告が出ない。
extension HarnessAdaptersPaletteCardKeyTests {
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

  private func accessibilityTexts(in window: NSWindow) throws -> [String] {
    flush(window)
    let root = try XCTUnwrap(window.contentView)
    var texts: [String] = []
    var queue: [NSObject] = [root]
    var visited: Set<ObjectIdentifier> = []
    while !queue.isEmpty {
      let current = queue.removeFirst()
      guard visited.insert(ObjectIdentifier(current)).inserted else { continue }
      if current.responds(to: NSSelectorFromString("accessibilityValue")),
        let val = current.value(forKey: "accessibilityValue") as? String, !val.isEmpty
      {
        texts.append(val)
      }
      if current.responds(to: NSSelectorFromString("accessibilityTitle")),
        let title = current.value(forKey: "accessibilityTitle") as? String, !title.isEmpty
      {
        texts.append(title)
      }
      if current.responds(to: NSSelectorFromString("accessibilityChildren")),
        let children = current.value(forKey: "accessibilityChildren") as? [Any]
      {
        for child in children {
          if let object = child as? NSObject { queue.append(object) }
        }
      }
      if let view = current as? NSView {
        for subview in view.subviews { queue.append(subview) }
      }
    }
    return texts
  }

  private func makeManagedManifest(
    kind: HarnessAgentKind, version: HarnessSemVer
  ) -> HarnessManagedAdapterManifest {
    HarnessManagedAdapterManifest(
      schemaVersion: HarnessManagedAdapterManifest.currentSchemaVersion,
      kind: kind,
      registryId: "\(kind.rawValue)-acp",
      version: version,
      installedAtMillis: 0,
      distribution: .binary(
        .init(
          platform: HarnessAdapterPersistence.supportedPlatform,
          archiveURL: "https://cdn.example.com/a.tar.gz",
          sha256: String(repeating: "a", count: 64),
          cmd: "bin/a",
          args: [],
          env: [:])))
  }

  private func renderListRowTexts(
    kind: HarnessAgentKind,
    status: HarnessAdapterStatus,
    coordinator: HarnessAdapterCoordinator,
    l10n: LocalizationStore
  ) throws -> [String] {
    let view = HarnessAdapterListRowView(
      kind: kind, status: status, workspaceHasOverride: false, coordinator: coordinator
    )
    .frame(width: 520, height: 32)
    .environment(\.localization, l10n)
    let window = host(NSHostingView(rootView: view), size: NSSize(width: 520, height: 48))
    return try accessibilityTexts(in: window)
  }

  /// 一覧面 `HarnessAdapterListRowView` で実解決エラーおよび操作エラーが
  /// `.updateAvailable`/`.upToDate` より優先して赤「要確認」を出し、進行中はバッジを出さないことを守る。
  func testAdapterListRowViewErrorOverridesUpdateAndUpToDateBadges() throws {
    enableSwiftUIAccessibility()
    let ja = LocalizationStore(language: .ja)
    let v1 = HarnessSemVer(major: 1, minor: 0, patch: 0)
    let v2 = HarnessSemVer(major: 2, minor: 0, patch: 0)
    let manifest = makeManagedManifest(kind: .claude, version: v1)
    let manager = HarnessAdapterTestSupport.makeTestAdapterManager(
      adaptersFolder: { TestScratch.caseDir }, pathProvider: { "/usr/bin:/bin" })
    let coord = HarnessAdapterCoordinator(manager: manager)

    // 1. 実解決エラー（node 欠落等）＋ .updateAvailable → 「更新」ではなく「要確認」が勝つ。
    let brokenStatus = HarnessAdapterStatus(
      kind: .claude, customCommand: nil, managedState: .installed(manifest), detectedPath: nil,
      nodeToolchain: .init(node: nil, npm: nil), activeSource: nil,
      updateState: .updateAvailable(installed: v1, latest: v2),
      resolutionError: .missingNodeRuntime(.claude))
    let brokenTexts = try renderListRowTexts(
      kind: .claude, status: brokenStatus, coordinator: coord, l10n: ja)
    XCTAssertTrue(
      brokenTexts.contains(ja.string(.harnessAdapterBadgeCheck)),
      "実解決エラー時は要確認バッジ（実際: \(brokenTexts)）")
    XCTAssertFalse(
      brokenTexts.contains(ja.format(.harnessAdapterBadgeUpdate, v2.description)),
      "実解決エラー時は更新バッジを出さない")

    // 2. 操作エラー（errorByKind）＋利用可能 .upToDate → 「最新」ではなく「要確認」が勝つ。
    let readyUpToDate = HarnessAdapterStatus(
      kind: .claude, customCommand: nil, managedState: .installed(manifest), detectedPath: nil,
      nodeToolchain: .init(node: "/usr/bin/node", npm: nil), activeSource: .managed(manifest),
      updateState: .upToDate(version: v1), resolutionError: nil)
    coord.applyPreviewState(errorByKind: [.claude: .httpError(statusCode: 500)])
    let opErrTexts = try renderListRowTexts(
      kind: .claude, status: readyUpToDate, coordinator: coord, l10n: ja)
    XCTAssertTrue(
      opErrTexts.contains(ja.string(.harnessAdapterBadgeCheck)), "操作エラー時は要確認バッジ（実際: \(opErrTexts)）")
    XCTAssertFalse(
      opErrTexts.contains(ja.string(.harnessAdapterBadgeUpToDate)), "操作エラー時は最新バッジを出さない")

    // 3. 進行中（activeOperationKinds）はエラーより優先してバッジを出さない。
    coord.applyPreviewState(
      activeOperationKinds: [.claude], errorByKind: [.claude: .httpError(statusCode: 500)])
    let activeTexts = try renderListRowTexts(
      kind: .claude, status: brokenStatus, coordinator: coord, l10n: ja)
    XCTAssertFalse(activeTexts.contains(ja.string(.harnessAdapterBadgeCheck)))
    XCTAssertFalse(activeTexts.contains(ja.string(.harnessAdapterBadgeUpToDate)))

    // 4. 対の検証: エラー無しなら .updateAvailable / .upToDate バッジが正しく表示される。
    coord.applyPreviewState()
    let cleanUpToDateTexts = try renderListRowTexts(
      kind: .claude, status: readyUpToDate, coordinator: coord, l10n: ja)
    XCTAssertTrue(cleanUpToDateTexts.contains(ja.string(.harnessAdapterBadgeUpToDate)))
    XCTAssertFalse(cleanUpToDateTexts.contains(ja.string(.harnessAdapterBadgeCheck)))

    let readyUpdate = HarnessAdapterStatus(
      kind: .claude, customCommand: nil, managedState: .installed(manifest), detectedPath: nil,
      nodeToolchain: .init(node: "/usr/bin/node", npm: nil), activeSource: .managed(manifest),
      updateState: .updateAvailable(installed: v1, latest: v2), resolutionError: nil)
    let cleanUpdateTexts = try renderListRowTexts(
      kind: .claude, status: readyUpdate, coordinator: coord, l10n: ja)
    XCTAssertTrue(
      cleanUpdateTexts.contains(ja.format(.harnessAdapterBadgeUpdate, v2.description)))
    XCTAssertFalse(cleanUpdateTexts.contains(ja.string(.harnessAdapterBadgeCheck)))
  }

  /// `HarnessAdapterCommandEditorView` の解決プレビューが 64 文字超コマンドを切断せず表示し、
  /// Bidi/Tag 不可視文字を `\u{XXXX}` 可視化＋警告バナー表示することを守る。
  func testCommandEditorViewShowsLongCommandFullAndHiddenCharWarningBanner() throws {
    enableSwiftUIAccessibility()
    let ja = LocalizationStore(language: .ja)
    let dir = TestScratch.caseDir.appendingPathComponent("view-cmd-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let resolver = HarnessAdapterResolver(adaptersFolder: { dir }, pathProvider: { dir.path })

    // 1. 64 文字超の正常コマンドは全文がプレビューに現れ、不可視文字警告は出ない。
    let longCmd =
      "/opt/custom/very-long-directory-name/bin/claude-agent-acp --stdio --tail-marker-80"
    XCTAssertGreaterThan(longCmd.unicodeScalars.count, 64)
    let cleanEditor = HarnessAdapterCommandEditorModel(
      kind: .claude, globalSaved: longCmd, workspaceSaved: nil, adapterResolver: resolver)
    let cleanView = HarnessAdapterCommandEditorView(editor: cleanEditor)
      .frame(width: 520)
      .environment(\.localization, ja)
    let cleanWindow = host(
      NSHostingView(rootView: cleanView), size: NSSize(width: 520, height: 360))
    let cleanTexts = try accessibilityTexts(in: cleanWindow)
    XCTAssertTrue(
      cleanTexts.contains { $0.contains("--tail-marker-80") },
      "64 文字超コマンドが切断されずプレビュー全文に表示される（実際: \(cleanTexts)）")
    XCTAssertFalse(
      cleanTexts.contains(ja.string(.harnessAdapterCmdPreviewHiddenWarn)),
      "正常コマンドでは不可視文字警告バナーを出さない")

    // 2. 実行コマンドに Bidi 制御文字が含まれると \u{202E} 可視化＋警告バナーを表示する。
    let spoofedEditor = HarnessAdapterCommandEditorModel(
      kind: .claude, globalSaved: "claude-acp \u{202E}spoof", workspaceSaved: nil,
      adapterResolver: resolver)
    let spoofedView = HarnessAdapterCommandEditorView(editor: spoofedEditor)
      .frame(width: 520)
      .environment(\.localization, ja)
    let spoofedWindow = host(
      NSHostingView(rootView: spoofedView), size: NSSize(width: 520, height: 360))
    let spoofedTexts = try accessibilityTexts(in: spoofedWindow)
    XCTAssertTrue(
      spoofedTexts.contains { $0.contains("\\u{202E}") },
      "Bidi 制御文字が \\u{202E} で可視化される（実際: \(spoofedTexts)）")
    XCTAssertTrue(
      spoofedTexts.contains(ja.string(.harnessAdapterCmdPreviewHiddenWarn)),
      "不可視文字検出時は警告バナーを表示する")

    // 3. workspace スコープで globalSaved 側に Unicode Tag 文字がある場合も可視化＋警告バナーを表示する。
    let globalHiddenEditor = HarnessAdapterCommandEditorModel(
      kind: .claude, globalSaved: "g-acp \u{E0041}tag", workspaceSaved: "ws-clean-acp",
      adapterResolver: resolver)
    let globalHiddenView = HarnessAdapterCommandEditorView(editor: globalHiddenEditor)
      .frame(width: 520)
      .environment(\.localization, ja)
    let globalHiddenWindow = host(
      NSHostingView(rootView: globalHiddenView), size: NSSize(width: 520, height: 360))
    let globalHiddenTexts = try accessibilityTexts(in: globalHiddenWindow)
    XCTAssertTrue(
      globalHiddenTexts.contains { $0.contains("\\u{E0041}") },
      "global プレビューの Tag 文字も \\u{E0041} で可視化される（実際: \(globalHiddenTexts)）")
    XCTAssertTrue(
      globalHiddenTexts.contains(ja.string(.harnessAdapterCmdPreviewHiddenWarn)),
      "global プレビュー側の不可視文字でも警告バナーを表示する")
  }
}
