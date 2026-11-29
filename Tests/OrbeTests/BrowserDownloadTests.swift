import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// ダウンロードファイル名無害化・連番衝突回避・保存先隔離・実 `WKDownload` 完了/拒否・
/// キャンセル・プロファイル削除時の進行中ダウンロード解放＋一覧除去を守る。
///
/// 壊れると何が起きるか。悪意あるファイル名で隠しファイルやディレクトリ外書き込みが起きる、
/// 長い日本語ファイル名が APFS 上限（255B）で保存失敗する、隔離テストが実 `~/Downloads` を汚す、
/// あるいは削除対象プロファイルの進行中 `WKDownload` が OS ストアを掴み続け履歴も残留する。
@MainActor
final class BrowserDownloadTests: OrbeTestCase {
  /// パス区切り・制御/Bidi・空白混在先頭ドット・UTF-8 200B 上限（拡張子維持）・衝突連番・保存先解決順を守る。
  func testDownloadPathSanitizesDotsWhitespaceUTF8BytesAndResolvesCollisions() throws {
    XCTAssertEqual(BrowserDownloadPath.sanitizeFilename(nil), "download")
    XCTAssertEqual(BrowserDownloadPath.sanitizeFilename("   "), "download")
    XCTAssertEqual(BrowserDownloadPath.sanitizeFilename("../../etc/passwd"), "passwd")
    XCTAssertEqual(BrowserDownloadPath.sanitizeFilename("a\\b:c\u{202E}d\u{0000}.txt"), "bcd.txt")
    XCTAssertEqual(BrowserDownloadPath.sanitizeFilename(". .bashrc"), "bashrc")
    XCTAssertEqual(BrowserDownloadPath.sanitizeFilename(".   ..env"), "env")
    XCTAssertEqual(BrowserDownloadPath.sanitizeFilename("...   "), "download")

    // マルチバイト日本語 200 文字（600B）は UTF-8 200B 以内へ切り詰めつつ拡張子を保つ。
    let longJapanese = String(repeating: "あ", count: 100) + ".pdf"
    let sanitizedLong = BrowserDownloadPath.sanitizeFilename(longJapanese)
    XCTAssertLessThanOrEqual(sanitizedLong.utf8.count, 200)
    XCTAssertTrue(sanitizedLong.hasSuffix(".pdf"), "拡張子を保持する: \(sanitizedLong)")

    // 既存衝突の連番解決（拡張子あり・なし）。
    let dir = TestScratch.caseDir.appendingPathComponent("dl-collision", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let first = BrowserDownloadPath.uniqueDestinationURL(in: dir, filename: "report.txt")
    XCTAssertEqual(first.lastPathComponent, "report.txt")
    try Data("1".utf8).write(to: first)
    let second = BrowserDownloadPath.uniqueDestinationURL(in: dir, filename: "report.txt")
    XCTAssertEqual(second.lastPathComponent, "report (1).txt")
    try Data("2".utf8).write(to: second)
    let third = BrowserDownloadPath.uniqueDestinationURL(in: dir, filename: "report.txt")
    XCTAssertEqual(third.lastPathComponent, "report (2).txt")

    let plainFirst = BrowserDownloadPath.uniqueDestinationURL(in: dir, filename: "README")
    try Data("r".utf8).write(to: plainFirst)
    XCTAssertEqual(
      BrowserDownloadPath.uniqueDestinationURL(in: dir, filename: "README").lastPathComponent,
      "README (1)")

    // 保存先解決順: directoryOverride > 隔離 StateDir/downloads。
    let originalOverride = BrowserDownloadManager.directoryOverride
    defer { BrowserDownloadManager.directoryOverride = originalOverride }
    XCTAssertEqual(BrowserDownloadManager.resolvedDirectory(), originalOverride)
    BrowserDownloadManager.directoryOverride = nil
    XCTAssertEqual(
      BrowserDownloadManager.resolvedDirectory(),
      StateDir.base()?.appendingPathComponent("downloads", isDirectory: true))
  }

  /// 実 `WKWebView` で表示不能 MIME と `<a download>` の双方が隔離フォルダへ保存・完了し、
  /// 読み込み状態が解除され、禁止スキーム（`file:`）のダウンロードは遮断される。
  func testRealWebViewDownloadsByMIMEAndAnchorClearsLoadingAndBlocksDisallowedSchemes() throws {
    let payload = Data("orbe-binary-payload".utf8)
    let pageHTML = """
      <!doctype html><html><body>
        <a id='ok-dl' href='/blob-file' download='note.txt'>ok</a>
        <a id='bad-dl' href='file:///etc/hosts' download='hosts'>bad</a>
      </body></html>
      """
    let server = try LocalLoopbackHTTPServer(responses: [
      "/page": .html(pageHTML),
      "/bin": .response(
        status: "200 OK",
        contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"archive.bin\"")],
        body: payload),
      "/blob-file": .response(
        status: "200 OK", contentType: "text/plain; charset=utf-8", body: Data("hello-dl".utf8)),
    ])
    defer { server.stop() }

    let (session, runtime) = try makeActiveSessionWithRuntime()
    defer { session.stop(flushingActiveTab: false) }
    var completedNames: [String] = []
    session.downloadManager.onDownloadCompleted = { completedNames.append($0.filename) }

    // 1. 表示不能 MIME（!canShowMIMEType）による自動ダウンロードと読み込み状態解除。
    runtime.load(server.url(for: "/bin"))
    pumpMain(
      until: { completedNames.contains("archive.bin") && !runtime.isLoading }, timeout: 8,
      "octet-stream ダウンロードが完了し isLoading が解除される")
    let binItem = try XCTUnwrap(
      session.downloadManager.items.first { $0.filename == "archive.bin" })
    let binURL = try XCTUnwrap(binItem.destinationURL)
    XCTAssertTrue(binURL.path.hasPrefix(TestScratch.caseDir.path), "隔離ディレクトリ配下へ保存")
    XCTAssertEqual(try Data(contentsOf: binURL), payload)

    // 2. <a download> クリックでのダウンロードと file: スキームの遮断。
    var pageLoaded = false
    runtime.onNavigationFinish = { pageLoaded = true }
    runtime.load(server.url(for: "/page"))
    pumpMain(until: { pageLoaded }, timeout: 5, "ページ読込完了")

    runtime.webView.evaluateJavaScript(
      "document.getElementById('ok-dl').click()", completionHandler: nil)
    pumpMain(
      until: { completedNames.contains("note.txt") }, timeout: 8,
      "<a download> でダウンロードが完了する")

    let countBeforeBlocked = session.downloadManager.items.count
    runtime.webView.evaluateJavaScript(
      "document.getElementById('bad-dl').click()", completionHandler: nil)
    XCTAssertTrue(
      holds(for: 0.3) { session.downloadManager.items.count == countBeforeBlocked },
      "file: スキームの <a download> は遮断されダウンロードを開始しない")
  }

  /// 進行中ダウンロードの個別キャンセル・完了消去、プロファイル削除時の対象プロファイル限定
  /// キャンセル＋一覧完全除去（他プロファイル非干渉）、および `session.stop()` の全キャンセルを守る。
  func testDownloadCancelClearCompletedProfileDeletionPurgeAndSessionStop() throws {
    let server = try LocalLoopbackHTTPServer(responses: [
      "/stream-a": .partialBinary(
        contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"stream-a.bin\"")],
        head: Data("part-a".utf8), totalLength: 1024 * 1024),
      "/stream-b": .partialBinary(
        contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"stream-b.bin\"")],
        head: Data("part-b".utf8), totalLength: 1024 * 1024),
      "/done-a": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"done-a.bin\"")],
        body: Data("done".utf8)),
    ])
    defer { server.stop() }

    let store = BrowserStore.inMemory()
    let session = BrowserSession(store: store, now: { Date(timeIntervalSince1970: 1_800_000_000) })
    session.start(initialWorkspaceId: UUID())
    session.setBrowserOpen(true)
    defer { session.stop(flushingActiveTab: false) }

    let profileA = store.profiles[0]
    let spaceA = try XCTUnwrap(store.freeSpaces.first { $0.profileId == profileA.id })

    // 1. 個別キャンセル（.cancelled 維持・.failed 非上書き）と clearCompleted。
    session.selectSpace(.free(spaceA.id))
    session.load(server.url(for: "/done-a"))
    pumpMain(
      until: { session.downloadManager.items.first?.state == .completed }, timeout: 8, "done-a 完了")
    _ = session.openTab(url: server.url(for: "/stream-a"))
    pumpMain(
      until: { session.downloadManager.activeDownloads.count == 1 }, timeout: 8, "stream-a 進行中")
    let cancelTargetId = try XCTUnwrap(session.downloadManager.activeDownloads.first?.id)
    session.downloadManager.cancel(cancelTargetId)
    XCTAssertEqual(
      session.downloadManager.items.first { $0.id == cancelTargetId }?.state, .cancelled)
    XCTAssertTrue(
      holds(for: 0.2) {
        session.downloadManager.items.first { $0.id == cancelTargetId }?.state == .cancelled
      }, "キャンセル後に .failed で上書きされない")
    session.downloadManager.clearCompleted()
    XCTAssertTrue(session.downloadManager.items.isEmpty, "進行中以外は clearCompleted で除去される")

    // 2. プロファイル A（完了 + 進行中）と B（進行中）を並存させ A を削除 → A 全除去・B 無傷 → stop で全キャンセル。
    try assertProfileDeletionPurgesTargetDownloads(session: session, server: server)
  }

  private func assertProfileDeletionPurgesTargetDownloads(
    session: BrowserSession, server: LocalLoopbackHTTPServer
  ) throws {
    let (profileA, profileB) = (session.store.profiles[0], session.store.profiles[1])
    let spaceA = try XCTUnwrap(session.store.freeSpaces.first { $0.profileId == profileA.id })
    let spaceB = try XCTUnwrap(session.store.freeSpaces.first { $0.profileId == profileB.id })
    session.selectSpace(.free(spaceA.id))
    _ = session.openTab(url: server.url(for: "/done-a"))
    pumpMain(
      until: { session.downloadManager.items.contains { $0.state == .completed } }, timeout: 8,
      "A の完了項目")
    _ = session.openTab(url: server.url(for: "/stream-a"))
    pumpMain(
      until: { session.downloadManager.activeDownloads.contains { $0.profileId == profileA.id } },
      timeout: 8, "A の進行中項目")

    session.selectSpace(.free(spaceB.id))
    _ = session.openTab(url: server.url(for: "/stream-b"))
    pumpMain(
      until: { session.downloadManager.activeDownloads.contains { $0.profileId == profileB.id } },
      timeout: 8, "B の進行中項目")

    XCTAssertTrue(session.deleteProfile(profileA.id, reassigningTo: profileB.id))
    XCTAssertFalse(
      session.downloadManager.items.contains { $0.profileId == profileA.id },
      "削除プロファイルの進行中・完了済みダウンロードをすべて解放・除去する")
    XCTAssertEqual(
      session.downloadManager.activeDownloads.map(\.profileId), [profileB.id],
      "他プロファイルの進行中ダウンロードは無傷で継続する")

    session.stop(flushingActiveTab: false)
    XCTAssertTrue(session.downloadManager.activeDownloads.isEmpty)
    XCTAssertEqual(session.downloadManager.items.first?.state, .cancelled)
  }

  private func makeActiveSessionWithRuntime() throws -> (BrowserSession, BrowserTabRuntime) {
    let store = BrowserStore.inMemory()
    let session = BrowserSession(store: store, now: { Date(timeIntervalSince1970: 1_800_000_000) })
    session.start(initialWorkspaceId: UUID())
    session.setBrowserOpen(true)
    let tab = try XCTUnwrap(session.openTab(url: nil))
    let runtime = try XCTUnwrap(session.materializeRuntime(for: tab))
    return (session, runtime)
  }
}
