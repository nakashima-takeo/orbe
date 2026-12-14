import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessAdapterPresentation` の全 33 エラー日英ローカライズ・回復案内、URL クエリ/資格情報伏字・
/// 制御文字無害化・ホームパス短縮、手動導入案内の実データ限定生成（非捏造）、および確定/不定進捗整形を守る。
///
/// 壊れると何が起きるか: 新規・既存エラーが汎用 `ioFailure` に落ちて回復手段が伝わらない、
/// URL のトークンや制御文字・ユーザーホームパスが UI へ生露出する、未取得 Registry や `agy` に対して
/// 架空の `npm install` コマンドを捏造する、または `.tar.gz` 展開の不定進捗が壊れる。
@MainActor
final class HarnessAdapterPresentationTests: OrbeTestCase {
  private let v1 = HarnessSemVer(major: 1, minor: 0, patch: 0)
  private let v2 = HarnessSemVer(major: 2, minor: 0, patch: 0)

  private func all33Errors() -> [HarnessAdapterError] {
    [
      .stateDirectoryUnavailable,
      .networkBlockedInTest,
      .cancelled,
      .operationInProgress(.claude),
      .invalidCustomCommand(.claude, "bad quote"),
      .unsafeManagedPath("symlink"),
      .corruptManagedAdapter(.codex, "broken manifest"),
      .missingNodeRuntime(.codex),
      .missingNodeToolchain(missing: ["node", "npm"]),
      .noAdapterInstalled,
      .adapterNotInstalled(.agy),
      .alreadyUpToDate(.claude, installed: v2, requested: v2),
      .downgradeNotAllowed(.claude, installed: v2, requested: v1),
      .unsupportedPlatform("x86_64"),
      .unsupportedDistribution(.agy),
      .unsupportedDistributionSwitch(.codex),
      .duplicateRegistryEntry("claude-acp"),
      .missingRegistryEntry("codex-acp"),
      .invalidRegistryFormat("missing agents"),
      .insecureURL("http://example.com/a.zip"),
      .tooManyRedirects(5),
      .httpError(statusCode: 502),
      .responseTooLarge(limitBytes: 1_048_576),
      .networkError("timeout"),
      .checksumMismatch(expected: "aaa", actual: "bbb"),
      .invalidChecksum("short"),
      .invalidArchive("corrupt"),
      .invalidRelativePath("../x"),
      .invalidEnvironmentVariable("PATH"),
      .invalidPackageSpec("bad@spec"),
      .packageInstallFailed("exit 1"),
      .invalidInstalledPackage("no bin"),
      .ioFailure("EACCES"),
    ]
  }

  /// 全 33 ケースが日英とも非空の固有メッセージを持ち（`default` 非落下）、回復対象のみ回復案内を含む。
  func testAll33ErrorsLocalizedAndRecovery() {
    let errors = all33Errors()
    XCTAssertEqual(errors.count, 33, "HarnessAdapterError 全 33 ケースを網羅")

    let ja = LocalizationStore(language: .ja)
    let en = LocalizationStore(language: .en)
    for error in errors {
      let jaMsg = HarnessAdapterPresentation.errorMessage(error, l10n: ja)
      let enMsg = HarnessAdapterPresentation.errorMessage(error, l10n: en)
      XCTAssertFalse(jaMsg.isEmpty, "ja 非空: \(error)")
      XCTAssertFalse(enMsg.isEmpty, "en 非空: \(error)")

      if case .ioFailure = error {
        XCTAssertTrue(jaMsg.contains("ファイル操作に失敗しました"))
        XCTAssertTrue(enMsg.contains("File operation failed"))
      } else {
        XCTAssertFalse(jaMsg.contains("ファイル操作に失敗しました"), "default 落ち禁止(ja): \(error)")
        XCTAssertFalse(enMsg.contains("File operation failed"), "default 落ち禁止(en): \(error)")
      }

      let jaHint = HarnessAdapterPresentation.recoveryHint(error, l10n: ja)
      let enHint = HarnessAdapterPresentation.recoveryHint(error, l10n: en)
      let formatted = HarnessAdapterPresentation.formattedError(error, l10n: ja)
      if let jaHint {
        XCTAssertFalse(jaHint.isEmpty)
        XCTAssertFalse((enHint ?? "").isEmpty)
        XCTAssertEqual(formatted, "\(jaMsg)\n\(jaHint)")
      } else {
        XCTAssertNil(enHint)
        XCTAssertEqual(formatted, jaMsg)
      }
    }

    XCTAssertNotNil(
      HarnessAdapterPresentation.recoveryHint(.unsupportedDistributionSwitch(.codex), l10n: ja))
    XCTAssertNotNil(HarnessAdapterPresentation.recoveryHint(.unsafeManagedPath("x"), l10n: ja))
    XCTAssertNil(HarnessAdapterPresentation.recoveryHint(.cancelled, l10n: ja))
    XCTAssertNil(HarnessAdapterPresentation.recoveryHint(.adapterNotInstalled(.claude), l10n: ja))
  }

  /// 生 URL クエリ・資格情報・フラグメント伏字、制御文字/ANSI/Bidi 無害化、
  /// およびホームパス短縮＋`agy acp` 引数付与を守る。
  func testSanitizesURLControlCharsAndHomePaths() {
    let ja = LocalizationStore(language: .ja)

    // 1. insecureURL の資格情報・クエリ・フラグメントを伏字除去。
    let rawURL = "http://user:TOP_SECRET@evil.example/bin.zip?token=QUERY_SECRET#FRAG_SECRET"
    let urlMsg = HarnessAdapterPresentation.errorMessage(.insecureURL(rawURL), l10n: ja)
    for leaked in ["TOP_SECRET", "QUERY_SECRET", "FRAG_SECRET"] {
      XCTAssertFalse(urlMsg.contains(leaked), "機密 \(leaked) が露出しない: \(urlMsg)")
    }
    XCTAssertTrue(urlMsg.contains("evil.example"))

    // 2. エラー詳細・短縮コマンドから ANSI / 制御文字 / Bidi / 改行を除去。
    let dirty = "\u{1B}[31m赤エラー\u{1B}[0m\u{0007}\u{202E}bidi\n改行"
    let cleanedErr = HarnessAdapterPresentation.errorMessage(.networkError(dirty), l10n: ja)
    let cleanedCmd = HarnessAdapterPresentation.shortCommand(dirty)
    for text in [cleanedErr, cleanedCmd] {
      for bad in ["\u{1B}", "\u{0007}", "\u{202E}", "\n"] {
        XCTAssertFalse(text.contains(bad), "禁止制御文字を除去")
      }
      XCTAssertTrue(text.contains("赤エラー"))
      XCTAssertTrue(text.contains("bidi"))
    }

    // 3. formattedPath は実ホームディレクトリを `~` 短縮し、`agy` のみ `acp` 引数を付与。
    let home = NSHomeDirectory()
    let agyPath = "\(home)/bin/agy"
    let claudePath = "\(home)/bin/claude-agent-acp"
    let formattedAgy = HarnessAdapterPresentation.formattedPath(agyPath, kind: .agy)
    let formattedClaude = HarnessAdapterPresentation.formattedPath(claudePath, kind: .claude)
    XCTAssertEqual(formattedAgy, "~/bin/agy acp")
    XCTAssertEqual(formattedClaude, "~/bin/claude-agent-acp")
    XCTAssertFalse(formattedAgy.contains(home), "実ホーム絶対パスを露出しない")
  }

  /// 手動導入案内は Registry 取得済みの実値のみからコピー行を生成し、
  /// 未取得時・取得エラー時・URL なし `.binary`・`agy` で架空コマンドを捏造しない。
  func testManualGuideUsesRegistryFactsOnly() {
    let ja = LocalizationStore(language: .ja)

    // 1. Registry 未取得: 全 3 CLI で copyGuide == nil、CLI 固有の一次仕様注記のみ。
    for kind in HarnessAgentKind.allCases {
      let guide = HarnessAdapterPresentation.manualGuide(
        kind: kind, registrySnapshot: nil, l10n: ja)
      XCTAssertNil(guide.copyGuide, "Registry 未取得時にコピーコマンドを捏造しない: \(kind)")
      XCTAssertFalse(guide.notes.joined().contains("npm install"))
    }
    let agyNotes = HarnessAdapterPresentation.manualGuide(
      kind: .agy, registrySnapshot: nil, l10n: ja
    ).notes.joined(separator: "\n")
    XCTAssertTrue(agyNotes.contains("agy acp"))
    let codexNotes = HarnessAdapterPresentation.manualGuide(
      kind: .codex, registrySnapshot: nil, l10n: ja
    ).notes.joined(separator: "\n")
    XCTAssertTrue(codexNotes.contains("DISABLE_MCP_CONFIG_FILTERING=true"))

    // 2. Registry 取得済み: .npx → pinnedPackage、.binary URL あり → 伏字済み公式 URL、
    //    .binary URL なし・失敗エントリ → copyGuide == nil。
    let snapshot = makeManualGuideSnapshot()

    let codexGuide = HarnessAdapterPresentation.manualGuide(
      kind: .codex, registrySnapshot: snapshot, l10n: ja)
    XCTAssertEqual(codexGuide.copyGuide?.copyText, "npm install -g @openai/codex-acp@1.0.0")
    XCTAssertFalse(codexGuide.notes.joined().contains("HIDE_ME"), "補足 URL もクエリ伏字")

    let claudeGuide = HarnessAdapterPresentation.manualGuide(
      kind: .claude, registrySnapshot: snapshot, l10n: ja)
    XCTAssertEqual(claudeGuide.copyGuide?.copyText, "https://github.com/org/claude-acp")
    XCTAssertFalse(claudeGuide.copyGuide?.copyText.contains("HIDE_REPO") ?? false)

    let agyGuide = HarnessAdapterPresentation.manualGuide(
      kind: .agy, registrySnapshot: snapshot, l10n: ja)
    XCTAssertNil(agyGuide.copyGuide, "URL なし binary は架空コピー行を作らない")

    let failedSnap = HarnessRegistrySnapshot(
      schemaVersion: "1", fetchedAt: Date(),
      entries: [.claude: .failure(.missingRegistryEntry("claude-acp"))])
    XCTAssertNil(
      HarnessAdapterPresentation.manualGuide(
        kind: .claude, registrySnapshot: failedSnap, l10n: ja
      ).copyGuide)
  }

  private func makeManualGuideSnapshot() -> HarnessRegistrySnapshot {
    let sha = String(repeating: "a", count: 64)
    let codexEntry = HarnessRegistryEntry(
      kind: .codex, id: "codex-acp", name: "Codex", version: v1,
      description: nil, license: nil, repositoryURL: nil,
      websiteURL: URL(string: "https://example.com/codex?secret=HIDE_ME#frag"),
      licenseURL: nil,
      distribution: .npx(.init(packageName: "@openai/codex-acp", version: v1, args: [], env: [:])))
    let claudeEntry = HarnessRegistryEntry(
      kind: .claude, id: "claude-acp", name: "Claude", version: v1,
      description: nil, license: nil,
      repositoryURL: URL(string: "https://github.com/org/claude-acp?token=HIDE_REPO"),
      websiteURL: nil, licenseURL: nil,
      distribution: .binary(
        .init(
          platform: HarnessAdapterPersistence.supportedPlatform,
          archiveURL: URL(string: "https://cdn.example.com/c.tar.gz")!,
          sha256: sha, cmd: "bin/c", args: [], env: [:])))
    let agyNoURL = HarnessRegistryEntry(
      kind: .agy, id: "antigravity-acp", name: "Agy", version: v1,
      description: nil, license: nil, repositoryURL: nil, websiteURL: nil, licenseURL: nil,
      distribution: .binary(
        .init(
          platform: HarnessAdapterPersistence.supportedPlatform,
          archiveURL: URL(string: "https://cdn.example.com/a.zip")!,
          sha256: sha, cmd: "bin/a", args: [], env: [:])))
    return HarnessRegistrySnapshot(
      schemaVersion: "1", fetchedAt: Date(),
      entries: [
        .codex: .success(codexEntry),
        .claude: .success(claudeEntry),
        .agy: .success(agyNoURL),
      ])
  }

  /// 確定進捗（0...1）と不定進捗（`nil`: `.tar.gz` 展開中 `totalEntries == nil` 等）の出し分けを守る。
  func testProgressTextAndFractionModes() {
    let ja = LocalizationStore(language: .ja)
    let en = LocalizationStore(language: .en)

    XCTAssertEqual(
      HarnessAdapterPresentation.progressFraction(
        for: .downloading(bytesReceived: 50, totalBytes: 200)),
      0.25)
    XCTAssertTrue(
      HarnessAdapterPresentation.progressText(
        for: .downloading(bytesReceived: 50, totalBytes: 200), l10n: ja
      ).contains("25%"))
    XCTAssertNil(
      HarnessAdapterPresentation.progressFraction(
        for: .downloading(bytesReceived: 50, totalBytes: nil)))

    XCTAssertEqual(
      HarnessAdapterPresentation.progressFraction(
        for: .extracting(entriesProcessed: 5, totalEntries: 10)),
      0.5)
    XCTAssertTrue(
      HarnessAdapterPresentation.progressText(
        for: .extracting(entriesProcessed: 5, totalEntries: 10), l10n: ja
      ).contains("5 / 10"))

    // .tar.gz ストリーミング展開（totalEntries == nil）は不定扱い＋件数表示。
    XCTAssertNil(
      HarnessAdapterPresentation.progressFraction(
        for: .extracting(entriesProcessed: 18, totalEntries: nil)))
    XCTAssertTrue(
      HarnessAdapterPresentation.progressText(
        for: .extracting(entriesProcessed: 18, totalEntries: nil), l10n: ja
      ).contains("18"))
    XCTAssertFalse(
      HarnessAdapterPresentation.progressText(
        for: .extracting(entriesProcessed: 0, totalEntries: nil), l10n: en
      ).contains("0"))

    for phase: HarnessAdapterProgress.Phase? in [
      nil, .verifying, .installingPackage, .activating, .removing,
    ] {
      XCTAssertNil(HarnessAdapterPresentation.progressFraction(for: phase))
      XCTAssertFalse(HarnessAdapterPresentation.progressText(for: phase, l10n: ja).isEmpty)
      XCTAssertFalse(HarnessAdapterPresentation.progressText(for: phase, l10n: en).isEmpty)
    }
  }
}
