import CryptoKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// チーム共有ルールと未信頼表示保護の追加境界——詳細面での運転中 DB 破損復帰、
/// `HarnessSharedRuleDetailModel` の fail-closed 防御、単一スナップショット一貫性、
/// `formatForUntrustedDisplay` の不可視・偽装文字エスケープと後半検知、単一行サニタイズを守る。
extension HarnessSharedRulesSettingsTests {
  struct CorruptibleStoreFixture {
    let store: HarnessConfigStore
    let raw: SQLiteDatabase
    let dbFile: URL
  }

  func openCorruptibleStore(subdir: String) throws -> CorruptibleStoreFixture {
    let folder = TestScratch.caseDir.appendingPathComponent(
      "\(subdir)/config", isDirectory: true)
    let seed = HarnessConfigStore.open(folder: folder)
    seed.close()
    let dbFile = folder.appendingPathComponent("db.sqlite")
    let raw = try SQLiteDatabase(url: dbFile)
    try raw.exec("PRAGMA journal_mode = DELETE; PRAGMA cache_size = 0;")
    let loaded = try HarnessConfigDatabase.verifyAndLoadInitial(raw)
    let store = HarnessConfigStore(
      opening: .opened(.init(database: HarnessConfigDatabase(raw), initialState: loaded)))
    return CorruptibleStoreFixture(store: store, raw: raw, dbFile: dbFile)
  }

  func corruptDatabase(at dbFile: URL, raw: SQLiteDatabase) throws {
    let size =
      (try FileManager.default.attributesOfItem(atPath: dbFile.path)[.size] as? Int) ?? 4096
    let handle = try FileHandle(forUpdating: dbFile)
    try handle.seek(toOffset: 0)
    try handle.write(contentsOf: Data(repeating: 0xFF, count: size))
    try handle.close()
    try raw.exec("PRAGMA shrink_memory;")
  }

  /// 詳細確認面での信頼付与・信頼取消中に DB 破損が起きたとき、スナップショットを再同期して
  /// 一覧面へ自動復帰し、DB 利用不可行の表示と全行操作抑止へ切り替わる。
  func testDetailDbCorruptionReturnsToOverviewOnTrustAndRevoke() throws {
    // 1. 信頼付与（trustFile）中の DB 破損で一覧面へ自動復帰・DB 利用不可へ切り替わる。
    let fx1 = try openCorruptibleStore(subdir: "shared-detail-trust-corrupt")
    defer { fx1.store.close() }
    let repoDir1 = try makeDir("detail-corrupt-1", git: true)
    try Data("rule-1\n".utf8).write(to: repoDir1.appendingPathComponent("CLAUDE.md"))
    try fx1.store.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .claude, scope: .global)

    let (palette1, ctrl1) = try openSharedRules(
      context: makeContext(store: fx1.store, dir: repoDir1))
    palette1.render.selected = try rowIndex(of: .fileStatus(.claudeMd), in: ctrl1)
    palette1.render.onActivate()
    XCTAssertEqual(ctrl1.page, .fileDetail(.claudeMd), "前提: 詳細確認面を表示中")

    try corruptDatabase(at: fx1.dbFile, raw: fx1.raw)
    palette1.render.onActivate()

    XCTAssertFalse(fx1.store.isAvailable)
    XCTAssertEqual(ctrl1.page, .overview, "詳細面での DB 破損時は一覧面へ自動復帰する")
    XCTAssertFalse(ctrl1.snapshot.isConfigAvailable)
    XCTAssertFalse(ctrl1.configSnapshot.isAvailable)
    XCTAssertNotNil(ctrl1.overviewError, "破損失敗メッセージを一覧面へ引き継ぐ")
    XCTAssertNil(ctrl1.detailError, "一覧復帰後は detailError をクリアする")
    XCTAssertTrue(
      ctrl1.overviewRows.contains {
        if case .configUnavailable = $0 { return true }
        return false
      }, "一覧面に DB 利用不可行が表示される")
    let disabledCliIdx = try rowIndex(of: .cliPolicy(file: .claudeMd, agent: .claude), in: ctrl1)
    XCTAssertFalse(palette1.render.rows[disabledCliIdx].enabled)

    // 2. 信頼取消（revokeTrust）中の DB 破損でも同様に一覧面へ自動復帰する。
    let fx2 = try openCorruptibleStore(subdir: "shared-detail-revoke-corrupt")
    defer { fx2.store.close() }
    let repoDir2 = try makeDir("detail-corrupt-2", git: true)
    try Data("rule-2\n".utf8).write(to: repoDir2.appendingPathComponent("CLAUDE.md"))
    let ctx2 = makeContext(store: fx2.store, dir: repoDir2)
    let scope2 = try XCTUnwrap(ctx2.repositoryTarget?.scope)
    try fx2.store.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .claude, scope: .global)
    let digest2 = try XCTUnwrap(
      HarnessSharedInstructionLoader.loadAll(
        target: ctx2.repositoryTarget, config: fx2.store.snapshot()
      ).entries.first?.digestSHA256)
    try fx2.store.setTrust(
      scope: scope2, kind: .instructionFile, name: "CLAUDE.md", digestSHA256: digest2)

    let (palette2, ctrl2) = try openSharedRules(context: ctx2)
    palette2.render.selected = try rowIndex(of: .fileStatus(.claudeMd), in: ctrl2)
    palette2.render.onActivate()
    XCTAssertEqual(ctrl2.page, .fileDetail(.claudeMd))

    try corruptDatabase(at: fx2.dbFile, raw: fx2.raw)
    palette2.render.onDelete()
    XCTAssertEqual(ctrl2.page, .overview, "信頼取消中の DB 破損でも一覧面へ自動復帰する")
    XCTAssertFalse(ctrl2.snapshot.isConfigAvailable)
    XCTAssertNotNil(ctrl2.overviewError)
    XCTAssertNil(ctrl2.detailError)
  }

  /// `HarnessSharedRuleDetailModel(isConfigAvailable: false)` は、読込済みエントリや既存信頼記録が
  /// 渡されてもダイジェスト・本文プレビュー・信頼／取消操作をすべて fail-closed で遮断する。
  func testDetailModelFailsClosedWhenConfigUnavailable() {
    let digest = String(repeating: "a", count: 64)
    let loadedEntry = HarnessSharedInstructionEntry(
      file: .claudeMd, filePath: "/tmp/repo/CLAUDE.md", policies: [:],
      status: .loaded(
        content: "secret", digestSHA256: digest, trustState: .untrusted,
        untrustedReason: .digestChanged),
      canTrust: true)

    let closedModel = HarnessSharedRuleDetailModel(
      entry: loadedEntry, trustedDigest: digest, isConfigAvailable: false, errorMessage: nil)
    XCTAssertNil(closedModel.loadedDigest, "DB 利用不可時はダイジェストを露出しない")
    XCTAssertNil(closedModel.trustedDigest, "DB 利用不可時は記録済み信頼ダイジェストも露出しない")
    XCTAssertNil(closedModel.contentPreview, "DB 利用不可時は本文プレビューを生成しない")
    XCTAssertFalse(closedModel.canTrust, "DB 利用不可時は信頼操作を抑止する")
    XCTAssertFalse(closedModel.canRevoke, "DB 利用不可時は取消操作を抑止する")

    let openModel = HarnessSharedRuleDetailModel(
      entry: loadedEntry, trustedDigest: digest, isConfigAvailable: true, errorMessage: nil)
    XCTAssertEqual(openModel.loadedDigest, digest)
    XCTAssertEqual(openModel.trustedDigest, digest)
    XCTAssertNotNil(openModel.contentPreview)
    XCTAssertTrue(openModel.canTrust)
    XCTAssertTrue(openModel.canRevoke)
  }

  /// 一覧面を開いた後に外部経路で `configStore` の方針・信頼記録が変更されても、再読込前の
  /// タブ切替・詳細表示・方針反転は単一スナップショット基準が一貫し split-brain 表示にならない。
  func testOverviewProjectionUsesSingleSnapshotConsistentlyWithoutSplitBrain() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("shared-ssot", git: true)
    try Data("rule-ssot\n".utf8).write(to: repoDir.appendingPathComponent("CLAUDE.md"))
    let ctx = makeContext(store: store, dir: repoDir)
    let scope = try XCTUnwrap(ctx.repositoryTarget?.scope)

    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .claude, scope: .global)
    let digest = try XCTUnwrap(
      HarnessSharedInstructionLoader.loadAll(target: ctx.repositoryTarget, config: store.snapshot())
        .entries.first?.digestSHA256)
    try store.setTrust(
      scope: scope, kind: .instructionFile, name: "CLAUDE.md", digestSHA256: digest)
    try store.setTrust(
      scope: scope, kind: .instructionFile, name: "AGENTS.md",
      digestSHA256: String(repeating: "b", count: 64))

    let (palette, ctrl) = try openSharedRules(context: ctx)
    let claudeIdx = try rowIndex(of: .cliPolicy(file: .claudeMd, agent: .claude), in: ctrl)
    let agentsStatusIdx = try rowIndex(of: .fileStatus(.agentsMd), in: ctrl)
    XCTAssertTrue(palette.render.rows[claudeIdx].label.contains("Orbe で補完"))
    XCTAssertEqual(palette.render.segments[0].indicator, .saved)
    XCTAssertEqual(ctrl.snapshot.entries.first { $0.file == .agentsMd }?.status, .skippedCliNative)
    XCTAssertTrue(palette.render.rows[agentsStatusIdx].enabled, "前提: 過去信頼あり不在 AGENTS.md は活性")

    // 外部経路から live configStore を書き換えた直後にタブ往復（再描画のみ）を実行する。
    try store.setSharedInstructionPolicy(
      .cliNative, file: .claudeMd, agent: .claude, scope: .global)
    try store.revokeTrust(scope: scope, kind: .instructionFile, name: "CLAUDE.md")
    try store.revokeTrust(scope: scope, kind: .instructionFile, name: "AGENTS.md")

    XCTAssertTrue(palette.render.onTab())
    XCTAssertTrue(palette.render.onTab())
    let refreshedIdx = try rowIndex(of: .cliPolicy(file: .claudeMd, agent: .claude), in: ctrl)
    let refreshedAgentsIdx = try rowIndex(of: .fileStatus(.agentsMd), in: ctrl)
    XCTAssertTrue(
      palette.render.rows[refreshedIdx].label.contains("Orbe で補完"),
      "再読込前の再描画では方針表示が単一スナップショットと一貫する")
    XCTAssertEqual(palette.render.segments[0].indicator, .saved, "タブ印も同一スナップショットと一貫する")
    XCTAssertTrue(
      palette.render.rows[refreshedAgentsIdx].enabled,
      "不在 AGENTS.md（.skippedCliNative）の過去信頼による活性状態も単一スナップショットを維持する")

    // CLAUDE.md 詳細面でも単一スナップショットの信頼記録を参照し、取消可能ヒントを維持する。
    palette.render.selected = try rowIndex(of: .fileStatus(.claudeMd), in: ctrl)
    palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .fileDetail(.claudeMd))
    XCTAssertEqual(
      palette.render.hint,
      LocalizationStore(language: .ja).string(.settingsHarnessSharedDetailHintRevoke),
      "詳細面の信頼記録参照も単一スナップショットを使い取消可能ヒントを維持する")
    palette.render.onLeft()

    // 一覧グローバルタブの onActivate() はスナップショット基準の反転値（.cliNative）を保存する。
    palette.render.selected = try rowIndex(
      of: .cliPolicy(file: .claudeMd, agent: .claude), in: ctrl)
    palette.render.onActivate()
    XCTAssertEqual(
      store.sharedInstructionPolicy(file: .claudeMd, agent: .claude, scope: .global), .cliNative,
      "スナップショット基準の .orbeAppend から反転した .cliNative を保存する")
    let toggledIdx = try rowIndex(of: .cliPolicy(file: .claudeMd, agent: .claude), in: ctrl)
    XCTAssertTrue(palette.render.rows[toggledIdx].label.contains("CLI 標準"))
  }

  /// `formatForUntrustedDisplay` の不可視・偽装文字エスケープ（`Default_Ignorable`・Bidi・
  /// 注釈書式・制御文字・単独 `\r`・行/段落区切り）、正常文字（`\n`/`\t`/CRLF/ZWJ/VS15/VS16）の
  /// 非誤検知、上限境界と 32,768 超後半検知、および実ファイル SHA-256 の生原本一致を検証する。
  func testUntrustedDisplayEscapesHiddenCharactersAndDetectsTrailingSpoofing() throws {
    let spoofingScalars: [(UnicodeScalar, String)] = [
      ("\u{202E}", "\\u{202E}"), ("\u{2066}", "\\u{2066}"), ("\u{061C}", "\\u{061C}"),
      ("\u{E0001}", "\\u{E0001}"), ("\u{E0041}", "\\u{E0041}"), ("\u{E007F}", "\\u{E007F}"),
      ("\u{E0100}", "\\u{E0100}"), ("\u{E01EF}", "\\u{E01EF}"), ("\u{FE00}", "\\u{FE00}"),
      ("\u{206A}", "\\u{206A}"), ("\u{FFF9}", "\\u{FFF9}"), ("\u{FFFB}", "\\u{FFFB}"),
      ("\u{FFFC}", "\\u{FFFC}"),
      ("\u{3164}", "\\u{3164}"), ("\u{0008}", "\\u{0008}"), ("\u{001B}", "\\u{001B}"),
      ("\u{007F}", "\\u{007F}"), ("\u{000D}", "\\u{000D}"), ("\u{200B}", "\\u{200B}"),
      ("\u{200C}", "\\u{200C}"), ("\u{2028}", "\\u{2028}"), ("\u{2029}", "\\u{2029}"),
      ("\u{2060}", "\\u{2060}"), ("\u{FEFF}", "\\u{FEFF}"), ("\u{00AD}", "\\u{00AD}"),
      ("\u{034F}", "\\u{034F}"), ("\u{180E}", "\\u{180E}"),
    ]
    for (scalar, expectedEscape) in spoofingScalars {
      let preview = HarnessTextSanitizer.formatForUntrustedDisplay("a\(scalar)b")
      XCTAssertTrue(preview.containsHiddenCharacters, "U+\(String(scalar.value, radix: 16)) を検知する")
      XCTAssertEqual(preview.text, "a\(expectedEscape)b")
      XCTAssertFalse(preview.truncated)
    }

    let benign = "line1\r\n\tline2\n👨‍👩‍👧‍👦\u{26A0}\u{FE0F}\u{26A0}\u{FE0E}日本語"
    let benignPreview = HarnessTextSanitizer.formatForUntrustedDisplay(benign)
    XCTAssertFalse(benignPreview.containsHiddenCharacters, "CRLF・タブ・ZWJ/VS15/VS16 絵文字を誤検知しない")
    XCTAssertFalse(benignPreview.truncated)
    XCTAssertEqual(benignPreview.text, "line1\n\tline2\n👨‍👩‍👧‍👦\u{26A0}\u{FE0F}\u{26A0}\u{FE0E}日本語")

    let exact = String(
      repeating: "あ", count: HarnessTextSanitizer.defaultUntrustedDisplayScalars)
    let exactRes = HarnessTextSanitizer.formatForUntrustedDisplay(exact)
    XCTAssertFalse(exactRes.truncated)
    XCTAssertFalse(exactRes.containsHiddenCharacters)
    XCTAssertEqual(exactRes.text.unicodeScalars.count, 32_768)

    let overRes = HarnessTextSanitizer.formatForUntrustedDisplay(exact + "い")
    XCTAssertTrue(overRes.truncated)
    XCTAssertFalse(overRes.containsHiddenCharacters)
    XCTAssertEqual(overRes.text.unicodeScalars.count, 32_768)

    let boundaryEscape = HarnessTextSanitizer.formatForUntrustedDisplay(
      "12345\u{202E}", maxScalars: 10)
    XCTAssertEqual(boundaryEscape.text, "12345", "上限をまたぐエスケープ断片を出力しない")
    XCTAssertTrue(boundaryEscape.truncated)
    XCTAssertTrue(boundaryEscape.containsHiddenCharacters)

    let trailingHidden = exact + "後続" + "\u{E0041}"
    let trailingRes = HarnessTextSanitizer.formatForUntrustedDisplay(trailingHidden)
    XCTAssertTrue(trailingRes.truncated)
    XCTAssertTrue(trailingRes.containsHiddenCharacters, "32,768 スカラー超の後半にある不可視文字も検知する")
    XCTAssertEqual(trailingRes.text.unicodeScalars.count, 32_768)

    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("shared-hidden-sha", git: true)
    try Data(trailingHidden.utf8).write(to: repoDir.appendingPathComponent("CLAUDE.md"))
    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .claude, scope: .global)
    let loaded = HarnessSharedInstructionLoader.loadAll(
      target: HarnessRepositoryTarget.resolve(path: repoDir.path), config: store.snapshot())
    let entry = try XCTUnwrap(loaded.entries.first { $0.file == .claudeMd })
    let expectedSha = SHA256.hash(data: Data(trailingHidden.utf8))
      .map { String(format: "%02x", $0) }.joined()
    XCTAssertEqual(entry.digestSHA256, expectedSha, "SHA-256 はエスケープ・切り詰め前の生原本と一致する")
    XCTAssertEqual(entry.content, trailingHidden, "保持される原本内容も無加工のまま")
  }

  /// `sanitizedWorkspaceName` の空落ち `"-"` 固定（`Default_Ignorable`/`U+FFF9` 含む）と、
  /// 信頼承認対象識別子（`targetHeaderPill`・`sanitizedTargetName`・`abbreviateHomePath`）の
  /// `.singleLineCommand` 可視化契約を守る。
  func testSingleLineContextSanitizersFallbackAndStripControlCharacters() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("shared-sanitize", git: true)

    for invisibleWs in ["\u{202E}\u{0007}\n\t", "\u{200B}\u{2060}\u{FFF9}\u{FFFC}\u{FEFF}"] {
      let controlWsCtx = makeContext(store: store, dir: repoDir, workspaceName: invisibleWs)
      XCTAssertEqual(controlWsCtx.sanitizedWorkspaceName, "-", "空落ち時は生文字列へ落とさず \"-\" 固定")
    }
    let normalWsCtx = makeContext(
      store: store, dir: repoDir, workspaceName: "dev\u{202E}\u{200B}\nws")
    XCTAssertEqual(normalWsCtx.sanitizedWorkspaceName, "dev ws")

    let l10n = LocalizationStore(language: .ja)
    try assertTargetIdentifierSanitization(store: store, l10n: l10n)

    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let dirtyHomePath = "\(home)/proj\u{202E}\u{200B}evil\nline2\u{0007}\u{00A0}\u{FFFC}/CLAUDE.md "
    let sanitizedPath = HarnessSettingsContext.abbreviateHomePath(dirtyHomePath)
    XCTAssertTrue(sanitizedPath.hasPrefix("~/"), "ホーム配下は ~ 短縮される")
    XCTAssertFalse(sanitizedPath.contains("\u{202E}"))
    XCTAssertFalse(sanitizedPath.contains("\u{200B}"))
    XCTAssertFalse(sanitizedPath.contains("\n"))
    XCTAssertFalse(sanitizedPath.contains("\u{0007}"))
    XCTAssertEqual(
      sanitizedPath,
      "~/proj\\u{202E}\\u{200B}evil\\u{000A}line2\\u{0007}\\u{00A0}\\u{FFFC}/CLAUDE.md\\u{0020}")
  }

  private func assertTargetIdentifierSanitization(
    store: HarnessConfigStore, l10n: LocalizationStore
  ) throws {
    let cases: [(path: String, expected: String)] = [
      ("/tmp/prod-app\u{200B}\u{202E}", "prod-app\\u{200B}\\u{202E}"),
      ("/tmp/   ", "\\u{0020}\\u{0020}\\u{0020}"),
      ("/tmp/ prod app ", "\\u{0020}prod app\\u{0020}"),
      ("/tmp/prod-app" + String(repeating: " ", count: 72) + "x", "prod-app…"),
      ("/tmp/prod-app\u{FFFC}", "prod-app\\u{FFFC}"),
    ]
    for item in cases {
      let scope = try XCTUnwrap(HarnessRepositoryScope.directory(item.path))
      let target = HarnessRepositoryTarget(worktreeRoot: item.path, scope: scope)
      let ctx = HarnessSettingsContext(
        configStore: store, workspaceId: UUID(), workspaceName: "ws",
        workspaceRootPath: "/tmp", tabCwd: nil, repositoryTarget: target)
      XCTAssertEqual(ctx.sanitizedTargetName, item.expected)
      XCTAssertEqual(ctx.targetHeaderPill(l10n: l10n).label, item.expected)
    }
  }
}
