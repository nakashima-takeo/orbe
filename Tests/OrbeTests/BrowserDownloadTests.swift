import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// ダウンロードファイル名無害化・予約/連番衝突回避・上限 100 の UUID フォールバック・
/// `Content-Disposition: attachment` 判定・保存先隔離・実 `WKDownload` 完了/拒否/失敗/中断・
/// サブフレーム遮断・同時/バースト/履歴上限・空タブ完全リセット・プロファイル削除解放を守る。
///
/// 壊れると何が起きるか。悪意あるファイル名でディレクトリ外書き込みや隠しファイル作成が起きる、
/// `Content-Disposition: attachment` のエクスポートが保存されず画面表示になる、クロスオリジン iframe や
/// 禁止スキーム・連打爆弾で無確認大量保存が起きる、途中切断やディレクトリ作成失敗で進行中枠がリークする、
/// あるいは空タブ初回ダウンロード後に URL や DB へゴミが残り再起動で再ダウンロードされる。
@MainActor
final class BrowserDownloadTests: OrbeTestCase {
  /// パス区切り・制御/Bidi・空白混在先頭ドット・UTF-8 200B 上限（拡張子維持）・
  /// `fallbackFilename`（`http`/`https` 限定）・`isAttachmentContentDisposition`・保存先解決順を守る。
  func testDownloadPathSanitizationFallbackFilenameAndAttachmentHeaderParsing() throws {
    XCTAssertEqual(BrowserDownloadPath.sanitizeFilename(nil), "download")
    XCTAssertEqual(BrowserDownloadPath.sanitizeFilename("   "), "download")
    XCTAssertEqual(BrowserDownloadPath.sanitizeFilename("../../etc/passwd"), "passwd")
    XCTAssertEqual(BrowserDownloadPath.sanitizeFilename("a\\b:c\u{202E}d\u{0000}.txt"), "bcd.txt")
    XCTAssertEqual(BrowserDownloadPath.sanitizeFilename(". .bashrc"), "bashrc")
    XCTAssertEqual(BrowserDownloadPath.sanitizeFilename(".   ..env"), "env")
    XCTAssertEqual(BrowserDownloadPath.sanitizeFilename("...   "), "download")

    // マルチバイト日本語 200 文字（604B）は UTF-8 200B 以内へ切り詰めつつ拡張子を保つ。
    let longJapanese = String(repeating: "あ", count: 200) + ".pdf"
    let sanitizedLong = BrowserDownloadPath.sanitizeFilename(longJapanese)
    XCTAssertLessThanOrEqual(sanitizedLong.utf8.count, 200)
    XCTAssertTrue(sanitizedLong.hasSuffix(".pdf"), "拡張子を保持する: \(sanitizedLong)")

    // fallbackFilename は http / https のみ lastPathComponent を採用し、blob: / data: / file: は nil。
    XCTAssertEqual(
      BrowserDownloadPath.fallbackFilename(for: URL(string: "https://example.com/dir/report.pdf")),
      "report.pdf")
    XCTAssertNil(BrowserDownloadPath.fallbackFilename(for: URL(string: "https://example.com/")))
    XCTAssertNil(
      BrowserDownloadPath.fallbackFilename(
        for: URL(string: "blob:http://127.0.0.1:8080/550e8400-e29b-41d4-a716-446655440000")))
    XCTAssertNil(
      BrowserDownloadPath.fallbackFilename(for: URL(string: "data:text/plain;base64,SGVsbG8=")))
    XCTAssertNil(BrowserDownloadPath.fallbackFilename(for: URL(string: "file:///etc/hosts")))
    XCTAssertNil(BrowserDownloadPath.fallbackFilename(for: nil))

    // Content-Disposition: disposition-type が attachment 完全一致のときだけ true（パラメータ内偽陽性を弾く）。
    let url = URL(string: "https://example.com/f")!
    for header in [
      "attachment", "ATTACHMENT; filename=\"a.csv\"", "  attachment ; filename*=UTF-8''a.csv",
    ] {
      let res = HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: "HTTP/1.1",
        headerFields: ["Content-Disposition": header])!
      XCTAssertTrue(BrowserTabRuntime.isAttachmentContentDisposition(res), "受理すべき: \(header)")
    }
    for header in ["inline; filename=\"attachment.html\"", "inline", "attachment-extra"] {
      let res = HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: "HTTP/1.1",
        headerFields: ["Content-Disposition": header])!
      XCTAssertFalse(BrowserTabRuntime.isAttachmentContentDisposition(res), "拒否すべき: \(header)")
    }
    let noHeader = HTTPURLResponse(
      url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
    XCTAssertFalse(BrowserTabRuntime.isAttachmentContentDisposition(noHeader))
    XCTAssertFalse(
      BrowserTabRuntime.isAttachmentContentDisposition(
        URLResponse(
          url: url, mimeType: "text/plain", expectedContentLength: 0, textEncodingName: nil)))

    // 保存先解決順: directoryOverride > 隔離 StateDir/downloads。
    let originalOverride = BrowserDownloadManager.directoryOverride
    defer { BrowserDownloadManager.directoryOverride = originalOverride }
    XCTAssertEqual(BrowserDownloadManager.resolvedDirectory(), originalOverride)
    BrowserDownloadManager.directoryOverride = nil
    XCTAssertEqual(
      BrowserDownloadManager.resolvedDirectory(),
      StateDir.base()?.appendingPathComponent("downloads", isDirectory: true))
  }

  /// ディスク既存・進行中予約（APFS 大文字小文字非区別）・連番上限 100 超過時の UUID フォールバックを守る。
  func testUniqueDestinationURLAvoidsDiskAndReservedCollisionsAndCapsAt100() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("dl-collision", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    // 既存ディスクファイル衝突（拡張子あり・なし）。
    let first = BrowserDownloadPath.uniqueDestinationURL(in: dir, filename: "report.txt")
    XCTAssertEqual(first.lastPathComponent, "report.txt")
    try Data("1".utf8).write(to: first)
    let second = BrowserDownloadPath.uniqueDestinationURL(in: dir, filename: "report.txt")
    XCTAssertEqual(second.lastPathComponent, "report (1).txt")
    try Data("2".utf8).write(to: second)
    XCTAssertEqual(
      BrowserDownloadPath.uniqueDestinationURL(in: dir, filename: "report.txt").lastPathComponent,
      "report (2).txt")

    let plainFirst = BrowserDownloadPath.uniqueDestinationURL(in: dir, filename: "README")
    try Data("r".utf8).write(to: plainFirst)
    XCTAssertEqual(
      BrowserDownloadPath.uniqueDestinationURL(in: dir, filename: "README").lastPathComponent,
      "README (1)")

    // 壊れたシンボリックリンク（dangling symlink）も既存エントリとして検知し連番回避する。
    let brokenLink = dir.appendingPathComponent("dangling.txt")
    try FileManager.default.createSymbolicLink(
      atPath: brokenLink.path, withDestinationPath: "/nonexistent/orbe-dangling-target")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: brokenLink.path), "前提: stat では存在しない壊れたリンク")
    XCTAssertEqual(
      BrowserDownloadPath.uniqueDestinationURL(in: dir, filename: "dangling.txt").lastPathComponent,
      "dangling (1).txt", "壊れたシンボリックリンクでも衝突回避して連番を振る")

    // ディスク未作成でも予約集合（大文字小文字違い含む）を避けて連番決定する。
    let emptyDir = TestScratch.caseDir.appendingPathComponent("dl-reserved", isDirectory: true)
    let reserved: Set<URL> = [
      emptyDir.appendingPathComponent("Draft.TXT"),
      emptyDir.appendingPathComponent("draft (1).txt"),
    ]
    XCTAssertEqual(
      BrowserDownloadPath.uniqueDestinationURL(
        in: emptyDir, filename: "draft.txt", excluding: reserved
      ).lastPathComponent, "draft (2).txt")

    // 連番上限 100: 1..99 占有時は (100)、1..100 全占有時は UUID サフィックスへフォールバック。
    var ninetyNine: Set<URL> = [emptyDir.appendingPathComponent("cap.txt")]
    for i in 1..<BrowserDownloadPath.maxUniqueCollisionIndex {
      ninetyNine.insert(emptyDir.appendingPathComponent("cap (\(i)).txt"))
    }
    XCTAssertEqual(
      BrowserDownloadPath.uniqueDestinationURL(
        in: emptyDir, filename: "cap.txt", excluding: ninetyNine
      ).lastPathComponent, "cap (100).txt")

    ninetyNine.insert(emptyDir.appendingPathComponent("cap (100).txt"))
    let capped = BrowserDownloadPath.uniqueDestinationURL(
      in: emptyDir, filename: "cap.txt", excluding: ninetyNine
    ).lastPathComponent
    XCTAssertTrue(capped.hasPrefix("cap-") && capped.hasSuffix(".txt"), "拡張子付き UUID: \(capped)")
    let uuidPart = String(capped.dropFirst("cap-".count).dropLast(".txt".count))
    XCTAssertNotNil(UUID(uuidString: uuidPart), "有効な UUID サフィックス: \(capped)")

    var plainFull: Set<URL> = [emptyDir.appendingPathComponent("NOTES")]
    for i in 1...BrowserDownloadPath.maxUniqueCollisionIndex {
      plainFull.insert(emptyDir.appendingPathComponent("NOTES (\(i))"))
    }
    let plainCapped = BrowserDownloadPath.uniqueDestinationURL(
      in: emptyDir, filename: "NOTES", excluding: plainFull
    ).lastPathComponent
    XCTAssertTrue(plainCapped.hasPrefix("NOTES-"))
    XCTAssertNotNil(UUID(uuidString: String(plainCapped.dropFirst("NOTES-".count))))
  }

  // MARK: - 共有補助

  func makeActiveSessionWithRuntime(
    store: BrowserStore = BrowserStore.inMemory(),
    now: @escaping () -> Date = { Date(timeIntervalSince1970: 1_800_000_000) }
  ) throws -> (BrowserSession, BrowserTabRuntime) {
    let session = BrowserSession(store: store, now: now)
    session.start(initialWorkspaceId: UUID())
    session.setBrowserOpen(true)
    let tab = try XCTUnwrap(session.openTab(url: nil))
    let runtime = try XCTUnwrap(session.ensureRuntime(for: tab))
    return (session, runtime)
  }

  func loadPageAndWait(_ runtime: BrowserTabRuntime, url: URL) {
    var finished = false
    runtime.onNavigationFinish = { finished = true }
    runtime.load(url)
    pumpMain(until: { finished }, timeout: 6, "\(url.path) の読込完了")
  }

  func clickElement(_ id: String, in webView: WKWebView) {
    var ok = false
    webView.evaluateJavaScript(
      "(() => { const el = document.getElementById('\(id)'); if (!el) return false; el.click(); return true; })()",
      in: nil, in: .page
    ) { res in
      DispatchQueue.main.async {
        if case .success(let b) = res, b as? Bool == true { ok = true }
      }
    }
    pumpMain(until: { ok }, timeout: 5, "要素 #\(id) クリック")
  }

  /// `Content-Length` なし（`expectedBytes == -1`）で KVO 進捗が 0 のまま `downloadDidFinish` が先着したとき、
  /// 保存先ファイルの `.fileSizeKey` 読み取りで `receivedBytes` が実ファイルサイズへ補正されることを決定論的に守る。
  func assertChunkedFinishResolvesFileSizeAheadOfKVO(
    session: BrowserSession, runtime: BrowserTabRuntime, url: URL
  ) throws {
    let originalHandler = runtime.onDownloadRequested
    var capturedDownload: WKDownload?
    runtime.onDownloadRequested = { download, fallback in
      capturedDownload = download
      originalHandler?(download, fallback)
    }
    defer { runtime.onDownloadRequested = originalHandler }

    var startedItem: BrowserDownloadItem?
    var finishedItem: BrowserDownloadItem?
    session.downloadManager.onDownloadStarted = { item in
      if item.filename == "race.bin" { startedItem = item }
    }
    session.downloadManager.onDownloadCompleted = { item in
      if item.filename == "race.bin" { finishedItem = item }
    }

    runtime.load(url)
    pumpMain(
      until: { startedItem != nil && capturedDownload != nil }, timeout: 8,
      "chunked 保留ダウンロードの保存先確定")
    let download = try XCTUnwrap(capturedDownload)
    let started = try XCTUnwrap(startedItem)
    let destination = try XCTUnwrap(started.destinationURL)
    XCTAssertEqual(started.expectedBytes, -1)
    XCTAssertEqual(started.receivedBytes, 0)

    let payload = Data(repeating: 0x41, count: 42)
    try payload.write(to: destination)
    session.downloadManager.downloadDidFinish(download)
    download.cancel(nil)

    let finished = try XCTUnwrap(finishedItem)
    XCTAssertEqual(finished.state, .completed)
    XCTAssertEqual(finished.receivedBytes, Int64(payload.count))
  }

  func waitForEmptyTabDownloadRecovery(
    session: BrowserSession, runtime: BrowserTabRuntime,
    expectedDownloadCount: Int, dlCount: () -> Int, _ label: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let tabId = runtime.tabId
    pumpMain(
      until: {
        dlCount() == expectedDownloadCount && session.runtimes[tabId] == nil
          && runtime.isInvalidated
      }, timeout: 8,
      "\(label) (dlCount=\(dlCount())/\(expectedDownloadCount), "
        + "hasRuntime=\(session.runtimes[tabId] != nil), isInvalidated=\(runtime.isInvalidated), "
        + "isLoading=\(runtime.isLoading), items=\(session.downloadManager.items.count))",
      file: file, line: line)
  }
}
