import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// 実 `WKDownload` の失敗経路（途中切断・ディレクトリ作成失敗と非リーク）・確定後 `onDownloadStarted`・
/// 進行中予約の衝突回避・chunked 完了サイズ反映・空タブ初回ダウンロード完全リセット・
/// 302 非 HTTP 遮断時の初回再試行維持・キャンセルおよびプロファイル削除解放を守る。
extension BrowserDownloadTests {
  /// 独立サーバー途中切断の `didFailWithError`・`.failed`・`onDownloadFailed`・`clearCompleted()` の進行中保護、
  /// 確定後 `onDownloadStarted` 発火（連番解決済み名）、およびディレクトリ作成失敗の非リークを守る。
  func testDownloadFailureByDisconnectDirectoryErrorAndStartAfterDestinationConfirmed() throws {
    let dir = try XCTUnwrap(BrowserDownloadManager.directoryOverride)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data("existing".utf8).write(to: dir.appendingPathComponent("report.txt"))

    let (cutServer, keepServer) = try makeDisconnectAndKeepServers()
    defer {
      cutServer.stop()
      keepServer.stop()
    }

    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    let (session, runtime) = try makeActiveSessionWithRuntime(now: { clock })
    defer { session.stop(flushingActiveTab: false) }
    var started: [BrowserDownloadItem] = []
    var failed: [BrowserDownloadItem] = []
    session.downloadManager.onDownloadStarted = { started.append($0) }
    session.downloadManager.onDownloadFailed = { failed.append($0) }

    // 1. 確定後 onDownloadStarted: 仮名ではなく衝突回避済みの実名と destinationURL で 1 回だけ発火する。
    runtime.load(keepServer.url(for: "/opaque-endpoint"))
    pumpMain(
      until: { session.downloadManager.items.first?.state == .completed }, timeout: 8,
      "衝突連番ファイルのダウンロード完了")
    XCTAssertEqual(started.count, 1)
    XCTAssertEqual(started[0].filename, "report (1).txt")
    XCTAssertEqual(started[0].destinationURL?.lastPathComponent, "report (1).txt")

    // 2. 独立サーバー途中切断で .failed・onDownloadFailed 発火し、clearCompleted で .failed のみ除去される。
    _ = session.openTab(url: cutServer.url(for: "/cut"))
    pumpMain(
      until: { started.contains { $0.filename == "cut.bin" } }, timeout: 8, "cut.bin 開始通知")
    _ = session.openTab(url: keepServer.url(for: "/keep"))
    pumpMain(
      until: { session.downloadManager.activeDownloads.count == 2 }, timeout: 8, "2 本進行中")
    cutServer.stop()
    pumpMain(
      until: { failed.contains { $0.filename == "cut.bin" } }, timeout: 8,
      "途中切断で didFailWithError → .failed・onDownloadFailed が発火する")
    let failedItem = try XCTUnwrap(failed.first { $0.filename == "cut.bin" })
    guard case .failed(let message) = failedItem.state else {
      return XCTFail("期待状態 .failed ではない: \(failedItem.state)")
    }
    XCTAssertFalse(message.isEmpty)
    XCTAssertEqual(session.downloadManager.activeDownloads.map(\.filename), ["keep.bin"])
    XCTAssertTrue(session.downloadManager.hasFinishedItems)
    session.downloadManager.clearCompleted()
    XCTAssertEqual(
      session.downloadManager.items.map(\.filename), ["keep.bin"],
      "clearCompleted() は .completed / .failed を除去し .inProgress を残す")
    session.downloadManager.cancelAll()
    session.downloadManager.clearCompleted()

    // 3. ディレクトリ作成失敗: .failed 遷移・onDownloadStarted 非発火・8 回失敗後も同時枠リークなし。
    try assertDirectoryCreateFailureDoesNotLeakSlots(
      session: session, runtime: runtime, url: keepServer.url(for: "/opaque-endpoint"),
      advanceClock: { clock += 6 })
  }

  /// 進行中予約の衝突回避（ディスク未作成かつ大小文字違い・非進行中は除外しない）と chunked 完了時サイズ反映を守る。
  func testDownloadReservationCollisionAvoidanceAndChunkedFinalSize() throws {
    let chunkBody = [Data("hello-".utf8), Data("chunked-body".utf8)]
    let expectedChunkData = chunkBody.reduce(Data(), +)
    let server = try LocalLoopbackHTTPServer(responses: [
      "/dup-hold": .partialBinary(
        contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"dup.bin\"")],
        head: Data("h".utf8), totalLength: 1024 * 1024),
      "/dup": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"DUP.BIN\"")],
        body: Data("dup".utf8)),
      "/chunked": .chunked(
        contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"chunked.bin\"")],
        chunks: chunkBody),
      "/chunked-race": .chunked(
        contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"race.bin\"")],
        chunks: [], holdOpen: true),
    ])
    defer { server.stop() }

    let (session, runtime) = try makeActiveSessionWithRuntime()
    defer { session.stop(flushingActiveTab: false) }
    let dir = try XCTUnwrap(BrowserDownloadManager.directoryOverride)
    let profileId = runtime.profileId

    // 1. 純粋ロジック: ディスク未作成の .inProgress 予約のみ大小文字無視で避け、.cancelled は除外しない。
    let syntheticItems = [
      BrowserDownloadItem(
        id: UUID(), profileId: profileId, filename: "dup.bin",
        destinationURL: dir.appendingPathComponent("dup.bin"),
        receivedBytes: 0, expectedBytes: 100, state: .inProgress),
      BrowserDownloadItem(
        id: UUID(), profileId: profileId, filename: "cancelled.bin",
        destinationURL: dir.appendingPathComponent("cancelled.bin"),
        receivedBytes: 0, expectedBytes: 100, state: .cancelled),
    ]
    let reserved = BrowserDownloadManager.reservedDestinationURLs(in: syntheticItems)
    XCTAssertEqual(
      BrowserDownloadPath.uniqueDestinationURL(in: dir, filename: "DUP.BIN", excluding: reserved)
        .lastPathComponent,
      "DUP (1).BIN", "ディスク未作成でも進行中予約を大小文字無視で避ける")
    XCTAssertEqual(
      BrowserDownloadPath.uniqueDestinationURL(
        in: dir, filename: "cancelled.bin", excluding: reserved
      ).lastPathComponent,
      "cancelled.bin", "キャンセル済み項目は予約扱いしない")

    // 2. 実 WKDownload 結合: 進行中 dup.bin 予約に対する DUP.BIN の衝突回避とキャンセル後再利用。
    var started: [BrowserDownloadItem] = []
    var completed: [BrowserDownloadItem] = []
    session.downloadManager.onDownloadStarted = { started.append($0) }
    session.downloadManager.onDownloadCompleted = { completed.append($0) }

    let holdTab = try XCTUnwrap(session.openTab(url: nil, activate: false))
    let holdRuntime = try XCTUnwrap(session.ensureRuntime(for: holdTab))
    holdRuntime.load(server.url(for: "/dup-hold"))
    pumpMain(
      until: { started.contains { $0.filename == "dup.bin" } }, timeout: 8, "dup.bin 進行中予約確定")

    runtime.load(server.url(for: "/dup"))
    pumpMain(until: { completed.count == 1 }, timeout: 8, "予約衝突回避後の保存完了")
    XCTAssertEqual(completed[0].filename, "DUP (1).BIN", "進行中予約を大小文字無視で避けて保存する")
    if let holdItem = session.downloadManager.items.first(where: { $0.filename == "dup.bin" }) {
      session.downloadManager.cancel(holdItem.id)
    }

    // Content-Length なしの chunked 転送でも完了時に実ファイルサイズ（18B）が receivedBytes へ反映される。
    runtime.load(server.url(for: "/chunked"))
    pumpMain(until: { completed.count == 2 }, timeout: 8, "chunked ダウンロード完了")
    let startedChunked = try XCTUnwrap(started.first { $0.filename == "chunked.bin" })
    XCTAssertEqual(startedChunked.expectedBytes, -1, "前提: chunked は開始時点で Content-Length なし")
    XCTAssertEqual(completed[1].receivedBytes, Int64(expectedChunkData.count))
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(completed[1].destinationURL)), expectedChunkData)

    // KVO 非同期更新より先に downloadDidFinish が到達しても保存先ファイルサイズで確定する。
    try assertChunkedFinishResolvesFileSizeAheadOfKVO(
      session: session, runtime: runtime, url: server.url(for: "/chunked-race"))
  }

  /// 空タブ初回ダウンロード切替後の完全リセット（Runtime・Store・DB）、コミット済みページ維持の対、
  /// および 302 非 HTTP 遮断時の初回再試行可否維持を守る。
  func testEmptyTabInitialDownloadResetsCompletelyAndNonHTTPRedirectPreservesRetry() throws {
    let server = try LocalLoopbackHTTPServer(responses: [
      "/dl": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"first.bin\"")],
        body: Data("first".utf8)),
      "/home": .html("<!doctype html><title>Home</title><p>stay</p>"),
      "/redir": .sequence([
        .redirect("orbe-blocked://launch"),
        .html("<!doctype html><title>Recovered</title><p>ok</p>"),
      ]),
    ])
    defer { server.stop() }

    // 1. 空タブ（実 SQLite Store）で session.load(dlURL) → ダウンロード切替後に全状態と DB URL が完全リセット。
    let dlURL = server.url(for: "/dl")
    let tabId: UUID
    do {
      let store = BrowserStore.open(language: .ja)
      XCTAssertTrue(store.available, "前提: 実 SQLite ストアが開かれている")
      let session = BrowserSession(store: store)
      session.start(initialWorkspaceId: UUID())
      session.setBrowserOpen(true)
      defer { session.stop(flushingActiveTab: false) }

      let tab = try XCTUnwrap(session.openTab(url: nil))
      tabId = tab.id
      var dlDone = false
      session.downloadManager.onDownloadCompleted = { _ in dlDone = true }
      session.load(dlURL)
      XCTAssertEqual(
        store.tab(id: tabId)?.url, dlURL, "前提: 遷移開始直後は一時的に dlURL が DB へ書き込まれる")
      let initialRuntime = try XCTUnwrap(session.activeRuntime)
      pumpMain(
        until: { dlDone && session.activeRuntime == nil && initialRuntime.isInvalidated },
        timeout: 8, "空タブ初回ダウンロード後にランタイムが 2 段階解放され未遷移へ戻る")
      nextTurn()
      XCTAssertNil(session.activeRuntime)
      XCTAssertTrue(initialRuntime.isInvalidated)
      XCTAssertNil(store.tab(id: tabId)?.url, "Store のタブ URL も nil へ戻る")
      XCTAssertEqual(store.tab(id: tabId)?.title, "")
    }
    let reopened = BrowserStore.open(language: .ja)
    XCTAssertTrue(reopened.available, "再読込した SQLite ストアが開ける")
    XCTAssertNil(reopened.tab(id: tabId)?.url, "再起動後の DB でも空タブ URL は NULL のまま")
    XCTAssertEqual(reopened.tab(id: tabId)?.title, "", "再起動後の DB でもタイトルは空のまま")

    // 2. 対の確かめ: コミット済みページからダウンロードしても元ページ状態はリセットされない。
    try assertCommittedPageDownloadPreservesState(server: server, dlURL: dlURL)

    // 3. 空タブからの 302 非 HTTP 遮断では lastRequestedURL / canReloadOrStop が維持され再読込で復帰できる。
    try assertNonHTTPRedirectPreservesInitialRetry(server: server)
  }

  private func assertCommittedPageDownloadPreservesState(
    server: LocalLoopbackHTTPServer, dlURL: URL
  ) throws {
    let (session, _) = try makeActiveSessionWithRuntime()
    defer { session.stop(flushingActiveTab: false) }
    let homeTabId = try XCTUnwrap(session.store.activeTab?.id)
    let homeURL = server.url(for: "/home")
    session.load(homeURL)
    let homeRuntime = try XCTUnwrap(session.activeRuntime)
    pumpMain(
      until: { homeRuntime.committedURL == homeURL && !homeRuntime.isLoading }, timeout: 6,
      "通常ページへの遷移完了")
    var dlDone = false
    session.downloadManager.onDownloadCompleted = { _ in dlDone = true }
    session.load(dlURL)
    pumpMain(until: { dlDone && !homeRuntime.isLoading }, timeout: 8, "既存ページ上のダウンロード完了")
    XCTAssertTrue(homeRuntime.hasNavigated)
    XCTAssertEqual(homeRuntime.committedURL, homeURL)
    XCTAssertEqual(session.store.tab(id: homeTabId)?.url, homeURL)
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
    // cancel() で delegate = nil 同期切り離し済みだが、WebKit 側非同期残響で .failed 上書きが起きないことを見張る。
    XCTAssertTrue(
      holds(for: 0.2) {
        session.downloadManager.items.first { $0.id == cancelTargetId }?.state == .cancelled
      }, "キャンセル後に .failed で上書きされない")
    session.downloadManager.clearCompleted()
    XCTAssertTrue(session.downloadManager.items.isEmpty)

    try assertProfileDeletionPurgesTargetDownloads(session: session, server: server)
  }

  // MARK: - 補助

  private func makeDisconnectAndKeepServers() throws -> (
    LocalLoopbackHTTPServer, LocalLoopbackHTTPServer
  ) {
    let cutServer = try LocalLoopbackHTTPServer(responses: [
      "/cut": .partialBinary(
        contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"cut.bin\"")],
        head: Data("head".utf8), totalLength: 1024 * 1024)
    ])
    let keepServer = try LocalLoopbackHTTPServer(responses: [
      "/keep": .partialBinary(
        contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"keep.bin\"")],
        head: Data("keep".utf8), totalLength: 1024 * 1024),
      "/opaque-endpoint": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"report.txt\"")],
        body: Data("new-report".utf8)),
    ])
    return (cutServer, keepServer)
  }

  private func assertDirectoryCreateFailureDoesNotLeakSlots(
    session: BrowserSession, runtime: BrowserTabRuntime, url: URL, advanceClock: () -> Void
  ) throws {
    let originalOverride = BrowserDownloadManager.directoryOverride
    defer { BrowserDownloadManager.directoryOverride = originalOverride }

    var startedCount = 0
    var failedItems: [BrowserDownloadItem] = []
    session.downloadManager.onDownloadStarted = { _ in startedCount += 1 }
    session.downloadManager.onDownloadFailed = { failedItems.append($0) }

    let blocker = TestScratch.caseDir.appendingPathComponent("not-a-directory")
    try Data("block".utf8).write(to: blocker)
    let brokenDir = blocker.appendingPathComponent("downloads", isDirectory: true)
    let expectedDirError: String
    do {
      try FileManager.default.createDirectory(at: brokenDir, withIntermediateDirectories: true)
      return XCTFail("前提: 通常ファイル配下へのディレクトリ作成は失敗する")
    } catch {
      expectedDirError = error.localizedDescription
    }
    BrowserDownloadManager.directoryOverride = brokenDir

    for step in 1...BrowserDownloadManager.maxConcurrentDownloads {
      let targetFailed = failedItems.count + 1
      advanceClock()
      runtime.load(url)
      pumpMain(until: { failedItems.count == targetFailed }, timeout: 8, "dir 作成失敗 \(step) 回目")
      XCTAssertEqual(startedCount, 0, "保存先作成失敗時は onDownloadStarted を発火しない")
      XCTAssertEqual(
        failedItems.last?.state, .failed(expectedDirError),
        "キャンセルエラーではなく createDirectory 失敗理由で即 .failed 遷移する")
      XCTAssertTrue(session.downloadManager.activeDownloads.isEmpty)
    }

    // 8 回連続失敗後も同時進行上限 8 枠をリークしておらず、正常ディレクトリ復帰後の 9 回目が完了する。
    BrowserDownloadManager.directoryOverride = originalOverride
    advanceClock()
    var recovered = false
    session.downloadManager.onDownloadCompleted = { _ in recovered = true }
    runtime.load(url)
    pumpMain(until: { recovered }, timeout: 8, "失敗後に同時進行枠がリークせず次ダウンロードが完了する")
  }

  private func assertNonHTTPRedirectPreservesInitialRetry(server: LocalLoopbackHTTPServer) throws {
    let (session, runtime) = try makeActiveSessionWithRuntime()
    defer { session.stop(flushingActiveTab: false) }
    let spy = BrowserNavigationPolicySpy(target: runtime)
    runtime.webView.navigationDelegate = spy
    let redirURL = server.url(for: "/redir")

    session.load(redirURL)
    pumpMain(
      until: {
        spy.decisions.contains { $0.url?.scheme == "orbe-blocked" && $0.policy == .cancel }
          && spy.failProvisionalCount >= 1 && !runtime.isProvisionalNavigation
      }, timeout: 6, "302 非 HTTP 遮断で provisional 失敗へ着地する")
    nextTurn()
    XCTAssertTrue(runtime.hasNavigated)
    XCTAssertEqual(runtime.lastRequestedURL, redirURL)
    XCTAssertEqual(runtime.rawURL, redirURL.absoluteString)
    XCTAssertTrue(runtime.canReloadOrStop, "302 非 HTTP 遮断後も初回再読込が有効のまま残る")
    XCTAssertEqual(session.store.activeTab?.url, redirURL)

    var recovered = false
    runtime.onNavigationFinish = { recovered = true }
    XCTAssertTrue(session.reloadPage())
    pumpMain(until: { recovered }, timeout: 6, "再読込で 2 回目の通常ページへ復帰できる")
    XCTAssertEqual(runtime.committedURL, redirURL)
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
    XCTAssertFalse(session.downloadManager.items.contains { $0.profileId == profileA.id })
    XCTAssertEqual(session.downloadManager.activeDownloads.map(\.profileId), [profileB.id])

    session.stop(flushingActiveTab: false)
    XCTAssertTrue(session.downloadManager.activeDownloads.isEmpty)
    XCTAssertEqual(session.downloadManager.items.first?.state, .cancelled)
  }
}
