import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// ACP アダプタ関連 SwiftUI ビューの表示優先順位・プレビュー可視化契約を実 `NSHostingView` ＋ AX ツリーで守る:
/// - `HarnessAdapterListRowView` の状態優先順位（進行中 → エラー → 更新／最新 → 未導入）
/// - `HarnessAdapterCommandEditorView` の 64 文字超全文表示（実行／グローバル行）・不可視文字 `\u{XXXX}` 可視化＋警告バナー・4,096 スカラー超過切り詰め警告バナー
///
/// 壊れると何が起きるか: `node` 欠落や更新失敗の異常行が一覧で「最新」／「更新」と誤表示されて見落とされる、
/// 未導入行が誤って赤「要確認」に化ける、または 65 文字以上のカスタムコマンドが無言切断され
/// 不可視文字混入や 4,096 文字超の末尾省略警告が出ない。
extension HarnessAdaptersPaletteCardKeyTests {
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
    return try accessibilityStaticTexts(in: window)
  }

  private func renderCommandEditorStaticTexts(
    globalSaved: String?,
    workspaceSaved: String?,
    resolver: HarnessAdapterResolver,
    l10n: LocalizationStore,
    height: CGFloat = 360
  ) throws -> (HarnessAdapterCommandEditorModel, [String]) {
    let editor = HarnessAdapterCommandEditorModel(
      kind: .claude, globalSaved: globalSaved, workspaceSaved: workspaceSaved,
      adapterResolver: resolver)
    let view = HarnessAdapterCommandEditorView(editor: editor)
      .frame(width: 520)
      .environment(\.localization, l10n)
    let window = host(NSHostingView(rootView: view), size: NSSize(width: 520, height: height))
    return (editor, try accessibilityStaticTexts(in: window))
  }

  /// 一覧面 `HarnessAdapterListRowView` で「進行中 → エラー → 更新／最新 → 未導入」の
  /// 4 段優先順位が保たれ、`.adapterNotInstalled` が赤「要確認」ではなく「未導入」バッジになることを守る。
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
    XCTAssertTrue(brokenTexts.contains(ja.string(.harnessAdapterBadgeCheck)), "\(brokenTexts)")
    XCTAssertFalse(brokenTexts.contains(ja.format(.harnessAdapterBadgeUpdate, v2.description)))

    // 2. 操作エラー（errorByKind）＋利用可能 .upToDate → 「最新」ではなく「要確認」が勝つ。
    let readyUpToDate = HarnessAdapterStatus(
      kind: .claude, customCommand: nil, managedState: .installed(manifest), detectedPath: nil,
      nodeToolchain: .init(node: "/usr/bin/node", npm: nil), activeSource: .managed(manifest),
      updateState: .upToDate(version: v1), resolutionError: nil)
    coord.applyPreviewState(errorByKind: [.claude: .httpError(statusCode: 500)])
    let opErrTexts = try renderListRowTexts(
      kind: .claude, status: readyUpToDate, coordinator: coord, l10n: ja)
    XCTAssertTrue(opErrTexts.contains(ja.string(.harnessAdapterBadgeCheck)), "\(opErrTexts)")
    XCTAssertFalse(opErrTexts.contains(ja.string(.harnessAdapterBadgeUpToDate)))

    // 3. 進行中（activeOperationKinds）はエラーより優先してバッジを出さない。
    coord.applyPreviewState(
      activeOperationKinds: [.claude], errorByKind: [.claude: .httpError(statusCode: 500)])
    let activeTexts = try renderListRowTexts(
      kind: .claude, status: brokenStatus, coordinator: coord, l10n: ja)
    XCTAssertFalse(activeTexts.contains(ja.string(.harnessAdapterBadgeCheck)))
    XCTAssertFalse(activeTexts.contains(ja.string(.harnessAdapterBadgeUpToDate)))

    // 4. エラー無しなら .updateAvailable / .upToDate、4 段目未導入は赤「要確認」ではなく「未導入」。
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
    XCTAssertTrue(cleanUpdateTexts.contains(ja.format(.harnessAdapterBadgeUpdate, v2.description)))
    XCTAssertFalse(cleanUpdateTexts.contains(ja.string(.harnessAdapterBadgeCheck)))

    let missingStatus = HarnessAdapterStatus(
      kind: .claude, customCommand: nil, managedState: .notInstalled, detectedPath: nil,
      nodeToolchain: .init(node: nil, npm: nil), activeSource: nil, updateState: nil,
      resolutionError: .adapterNotInstalled(.claude))
    let missingTexts = try renderListRowTexts(
      kind: .claude, status: missingStatus, coordinator: coord, l10n: ja)
    XCTAssertTrue(
      missingTexts.contains(ja.string(.harnessAdapterBadgeMissing)),
      "未導入状態では未導入バッジを表示する（実際: \(missingTexts)）")
    XCTAssertFalse(
      missingTexts.contains(ja.string(.harnessAdapterBadgeCheck)),
      "未導入状態はエラー扱いせず要確認バッジを出さない")
  }

  /// `HarnessAdapterCommandEditorView` の解決プレビュー（`AXStaticText` のみ・入力欄 `AXTextArea` 除外）が
  /// 実行行および workspace スコープのグローバル行で 64 文字超を非切断表示し、不可視文字を `\u{XXXX}` 可視化＋警告バナー表示することを守る。
  func testCommandEditorViewShowsLongCommandFullAndHiddenCharWarningBanner() throws {
    enableSwiftUIAccessibility()
    let ja = LocalizationStore(language: .ja)
    let dir = TestScratch.caseDir.appendingPathComponent("view-cmd-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let resolver = HarnessAdapterResolver(adaptersFolder: { dir }, pathProvider: { dir.path })

    // 1. 64 文字超の正常コマンドはプレビュー staticText に全文が現れ、不可視・切り詰め警告は出ない。
    let longCmd =
      "/opt/custom/very-long-directory-name/bin/claude-agent-acp --stdio --tail-marker-80"
    XCTAssertGreaterThan(longCmd.unicodeScalars.count, 64)
    let (_, cleanTexts) = try renderCommandEditorStaticTexts(
      globalSaved: longCmd, workspaceSaved: nil, resolver: resolver, l10n: ja)
    XCTAssertTrue(
      cleanTexts.contains { $0.contains("--tail-marker-80") },
      "64 文字超コマンドが入力欄抜きでもプレビュー staticText に全文表示される（実際: \(cleanTexts)）")
    XCTAssertFalse(cleanTexts.contains(ja.string(.harnessAdapterCmdPreviewHiddenWarn)))
    XCTAssertFalse(cleanTexts.contains(ja.string(.harnessAdapterCmdPreviewTruncWarn)))

    // 2. 実行コマンドに Bidi 制御文字が含まれると \u{202E} 可視化＋警告バナーを表示する。
    let (_, spoofedTexts) = try renderCommandEditorStaticTexts(
      globalSaved: "claude-acp \u{202E}spoof", workspaceSaved: nil, resolver: resolver, l10n: ja)
    XCTAssertTrue(spoofedTexts.contains { $0.contains("\\u{202E}") }, "\(spoofedTexts)")
    XCTAssertTrue(spoofedTexts.contains(ja.string(.harnessAdapterCmdPreviewHiddenWarn)))

    // 3. workspace スコープで globalSaved 側に Unicode Tag 文字がある場合も可視化＋警告バナーを表示する。
    let (_, globalHiddenTexts) = try renderCommandEditorStaticTexts(
      globalSaved: "g-acp \u{E0041}tag", workspaceSaved: "ws-clean-acp", resolver: resolver,
      l10n: ja)
    XCTAssertTrue(globalHiddenTexts.contains { $0.contains("\\u{E0041}") }, "\(globalHiddenTexts)")
    XCTAssertTrue(globalHiddenTexts.contains(ja.string(.harnessAdapterCmdPreviewHiddenWarn)))

    // 4. workspace スコープのグローバル行でも 64 文字超が切断されず全文表示される。
    let (wsEditor, wsLongGlobalTexts) = try renderCommandEditorStaticTexts(
      globalSaved: longCmd, workspaceSaved: "ws-short", resolver: resolver, l10n: ja)
    XCTAssertEqual(wsEditor.activeScope, .workspace)
    XCTAssertTrue(
      wsLongGlobalTexts.contains { $0.contains("--tail-marker-80") },
      "workspace スコープのグローバル行にも 64 文字超が非切断表示される（実際: \(wsLongGlobalTexts)）")
    XCTAssertFalse(wsLongGlobalTexts.contains(ja.string(.harnessAdapterCmdPreviewHiddenWarn)))
  }

  /// `HarnessAdapterCommandEditorView` で 4,096 スカラー超過コマンド時に
  /// `.harnessAdapterCmdPreviewTruncWarn` 警告バナーが表示され、上限ちょうどでは表示されないことを守る。
  func testCommandEditorViewShowsTruncationWarningBannerOverLimit() throws {
    enableSwiftUIAccessibility()
    let ja = LocalizationStore(language: .ja)
    let dir = TestScratch.caseDir.appendingPathComponent("view-trunc-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let resolver = HarnessAdapterResolver(adaptersFolder: { dir }, pathProvider: { dir.path })

    let exactMax = String(
      repeating: "a", count: HarnessAdapterPresentation.maxCommandPreviewScalars)
    let overMax = exactMax + "Z"

    let (_, exactTexts) = try renderCommandEditorStaticTexts(
      globalSaved: exactMax, workspaceSaved: nil, resolver: resolver, l10n: ja, height: 500)
    XCTAssertFalse(
      exactTexts.contains(ja.string(.harnessAdapterCmdPreviewTruncWarn)),
      "4,096 スカラーちょうどでは切り詰め警告バナーを出さない")

    let (_, execTruncTexts) = try renderCommandEditorStaticTexts(
      globalSaved: overMax, workspaceSaved: nil, resolver: resolver, l10n: ja, height: 500)
    XCTAssertTrue(
      execTruncTexts.contains(ja.string(.harnessAdapterCmdPreviewTruncWarn)),
      "実行プレビューが 4,096 スカラー超過のとき切り詰め警告バナーを表示する")
    XCTAssertFalse(execTruncTexts.contains(ja.string(.harnessAdapterCmdPreviewHiddenWarn)))

    let (wsEditor, globalTruncTexts) = try renderCommandEditorStaticTexts(
      globalSaved: overMax, workspaceSaved: "ws-short", resolver: resolver, l10n: ja, height: 500)
    XCTAssertEqual(wsEditor.activeScope, .workspace)
    XCTAssertTrue(
      globalTruncTexts.contains(ja.string(.harnessAdapterCmdPreviewTruncWarn)),
      "workspace スコープのグローバル行が 4,096 スカラー超過のときも切り詰め警告バナーを表示する")
  }
}
