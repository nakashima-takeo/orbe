import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// 自動ダウンロード連打（Download Bomb）保護——同時進行 8 件上限、バースト 10 件 / 5 秒上限、
/// および履歴 100 件上限（最古の完了項目から破棄しつつ進行中項目を保護）を守る。
extension BrowserDownloadTests {
  /// 同時進行 8 件上限（超過時即却下＋1 件キャンセル後の枠回復）を守る。
  func testDownloadEnforcesConcurrentLimitOf8AndRecoversSlotAfterCancel() throws {
    let partialRoute: LocalLoopbackHTTPServer.Route = .partialBinary(
      contentType: "application/octet-stream",
      headers: [("Content-Disposition", "attachment; filename=\"hold.bin\"")],
      head: Data("h".utf8), totalLength: 1024 * 1024)
    let serverA = try LocalLoopbackHTTPServer(responses: [
      "/s1": partialRoute, "/s2": partialRoute, "/s3": partialRoute,
      "/s4": partialRoute, "/s5": partialRoute,
    ])
    let serverB = try LocalLoopbackHTTPServer(responses: [
      "/s6": partialRoute, "/s7": partialRoute, "/s8": partialRoute,
      "/s9": partialRoute, "/s10": partialRoute,
    ])
    defer {
      serverA.stop()
      serverB.stop()
    }

    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    let (session, runtime) = try makeActiveSessionWithRuntime(now: { clock })
    defer { session.stop(flushingActiveTab: false) }
    let profileId = runtime.profileId

    // 同一 host:port あたり 6 接続制限を避けるため 2 台へ分散して 8 本同時進行を作る。
    let initialURLs = [
      serverA.url(for: "/s1"), serverA.url(for: "/s2"), serverA.url(for: "/s3"),
      serverA.url(for: "/s4"), serverB.url(for: "/s6"), serverB.url(for: "/s7"),
      serverB.url(for: "/s8"), serverB.url(for: "/s9"),
    ]
    for (idx, url) in initialURLs.enumerated() {
      clock += 1
      _ = session.openTab(url: url)
      pumpMain(
        until: { session.downloadManager.activeDownloads(for: profileId).count == idx + 1 },
        timeout: 8, "\(idx + 1) 本目が進行中になる")
    }

    // 9 本目は didBecome 到達後に同時 8 件上限で即却下され一覧へ追加されない。
    let extraTab = try XCTUnwrap(session.openTab(url: nil))
    let extraRuntime = try XCTUnwrap(session.ensureRuntime(for: extraTab))
    let spy = BrowserNavigationPolicySpy(target: extraRuntime)
    extraRuntime.webView.navigationDelegate = spy
    defer {
      withExtendedLifetime(spy) {}
      if !extraRuntime.isInvalidated { extraRuntime.webView.navigationDelegate = extraRuntime }
    }
    clock += 1
    extraRuntime.load(serverA.url(for: "/s5"))
    pumpMain(until: { spy.responseDownloadCount == 1 }, timeout: 8, "9 本目が didBecome へ到達する")
    XCTAssertEqual(
      session.downloadManager.activeDownloads(for: profileId).count, 8,
      "9 本目は同時上限 8 で却下される")
    XCTAssertEqual(session.downloadManager.items.count, 8)

    // 1 本キャンセルして枠を空けると 10 本目が受理される。
    let firstId = try XCTUnwrap(session.downloadManager.activeDownloads(for: profileId).first?.id)
    session.downloadManager.cancel(firstId)
    XCTAssertEqual(session.downloadManager.activeDownloads(for: profileId).count, 7)

    clock += 6
    extraRuntime.load(serverB.url(for: "/s10"))
    pumpMain(
      until: { session.downloadManager.activeDownloads(for: profileId).count == 8 }, timeout: 8,
      "空き枠ができた後は新規ダウンロードが再び受理される")
  }

  /// バースト上限 10 件 / 5 秒（+4.9 秒却下・+5.0 秒受理）および履歴 100 件上限（進行中保護）を守る。
  func testDownloadEnforcesBurstLimit10Per5SecondsAndHistoryLimit100() throws {
    let server = try LocalLoopbackHTTPServer(responses: [
      "/fast": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"fast.bin\"")],
        body: Data("ok".utf8))
    ])
    defer { server.stop() }

    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    let (session, runtime) = try makeActiveSessionWithRuntime(now: { clock })
    defer { session.stop(flushingActiveTab: false) }
    let spy = BrowserNavigationPolicySpy(target: runtime)
    runtime.webView.navigationDelegate = spy
    defer {
      withExtendedLifetime(spy) {}
      if !runtime.isInvalidated { runtime.webView.navigationDelegate = runtime }
    }
    let fastURL = server.url(for: "/fast")

    // 1. 同一時刻に 10 件連続完了させる。
    for i in 1...BrowserDownloadManager.maxDownloadsPerBurstWindow {
      runtime.load(fastURL)
      pumpMain(
        until: {
          session.downloadManager.items.count == i
            && session.downloadManager.activeDownloads(for: runtime.profileId).isEmpty
        },
        timeout: 8, "バースト \(i) 件目完了")
    }

    // 2. +4.9 秒（5 秒窓内）の 11 件目は didBecome 到達後に即却下される。
    clock += BrowserDownloadManager.burstWindowSeconds - 0.1
    let didBecomeBefore = spy.responseDownloadCount
    runtime.load(fastURL)
    pumpMain(
      until: { spy.responseDownloadCount == didBecomeBefore + 1 }, timeout: 8,
      "11 件目が didBecome へ到達する")
    XCTAssertEqual(session.downloadManager.items.count, 10, "5 秒窓内の 11 件目はバースト制限で却下される")

    // 3. さらに +0.1 秒（ちょうど 5.0 秒経過）で窓外となり 12 件目が受理・完了する。
    clock += 0.1
    runtime.load(fastURL)
    pumpMain(
      until: {
        session.downloadManager.items.count == 11
          && session.downloadManager.activeDownloads(for: runtime.profileId).isEmpty
      },
      timeout: 8, "5 秒経過後は再び受理される")

    // 4. 履歴上限（実 attach 経路 DI＋最古 .inProgress 保護・最古 .completed 破棄、および 100 件既定境界）。
    try assertHistoryLimitPreservesInProgress()
  }

  private func assertHistoryLimitPreservesInProgress() throws {
    var routes: [String: LocalLoopbackHTTPServer.Route] = [
      "/hold": .partialBinary(
        contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"keep-active.bin\"")],
        head: Data("a".utf8), totalLength: 1024 * 1024)
    ]
    for i in 1...4 {
      routes["/done\(i)"] = .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"done-\(i).bin\"")],
        body: Data("\(i)".utf8))
    }
    let server = try LocalLoopbackHTTPServer(responses: routes)
    defer { server.stop() }

    // 4-a. 実 WKDownload 経路: maxHistoryItems DI (4 件) で進行中保護と最古完了破棄を検証。
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    let store = BrowserStore.inMemory(language: .ja)
    let manager = BrowserDownloadManager(maxHistoryItems: 4, now: { clock })
    let session = BrowserSession(store: store, downloadManager: manager, now: { clock })
    defer { session.stop(flushingActiveTab: false) }
    session.start(initialWorkspaceId: UUID(), workspaceName: "orbe")
    session.setBrowserOpen(true)

    let holdTab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    let holdRuntime = try XCTUnwrap(session.ensureRuntime(for: holdTab))
    let profileId = holdRuntime.profileId
    holdRuntime.load(server.url(for: "/hold"))
    pumpMain(
      until: {
        manager.activeDownloads(for: profileId).contains { $0.filename == "keep-active.bin" }
      },
      timeout: 8, "最古の進行中項目が確定する")
    let pinnedInProgressId = try XCTUnwrap(
      manager.activeDownloads(for: profileId).first { $0.filename == "keep-active.bin" }?.id)

    let workTab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    let workRuntime = try XCTUnwrap(session.ensureRuntime(for: workTab))
    var completedCount = 0
    manager.onDownloadCompleted = { _ in completedCount += 1 }
    for (index, path) in ["/done1", "/done2", "/done3", "/done4"].enumerated() {
      clock += 6
      workRuntime.load(server.url(for: path))
      pumpMain(
        until: { completedCount == index + 1 }, timeout: 8, "完了 \(index + 1) 件目")
    }

    XCTAssertEqual(manager.items.count, 4, "実 attach 経路で maxHistoryItems 上限へ収まる")
    XCTAssertTrue(
      manager.items.contains { $0.id == pinnedInProgressId },
      "最古でも進行中項目は履歴上限の切り捨て対象にしない")
    XCTAssertFalse(
      manager.items.contains { $0.filename == "done-1.bin" },
      "最古の完了項目から順に破棄される")
    XCTAssertTrue(manager.items.contains { $0.filename == "done-4.bin" })
    assertDefaultHistoryLimitTrim(profileId: workRuntime.profileId)
  }

  private func assertDefaultHistoryLimitTrim(profileId: UUID) {
    XCTAssertEqual(BrowserDownloadManager.maxHistoryItems, 100)
    let oldestActiveId = UUID()
    let oldestCompletedId = UUID()
    var history: [BrowserDownloadItem] = (0..<99).map { idx in
      BrowserDownloadItem(
        id: UUID(), profileId: profileId, filename: "hist-\(idx).bin", destinationURL: nil,
        receivedBytes: 1, expectedBytes: 1, state: .completed)
    }
    history.append(
      BrowserDownloadItem(
        id: oldestCompletedId, profileId: profileId, filename: "oldest-done.bin",
        destinationURL: nil, receivedBytes: 1, expectedBytes: 1, state: .completed))
    history.append(
      BrowserDownloadItem(
        id: oldestActiveId, profileId: profileId, filename: "oldest-active.bin",
        destinationURL: nil, receivedBytes: 0, expectedBytes: 100, state: .inProgress))
    BrowserDownloadManager.trimHistory(&history, maxItems: BrowserDownloadManager.maxHistoryItems)
    XCTAssertEqual(history.count, BrowserDownloadManager.maxHistoryItems)
    XCTAssertTrue(history.contains { $0.id == oldestActiveId })
    XCTAssertFalse(history.contains { $0.id == oldestCompletedId })
  }

  func assertReservedDestinationURLsLogic(dir: URL, profileId: UUID) {
    let inProgressId = UUID()
    let syntheticItems = [
      BrowserDownloadItem(
        id: inProgressId, profileId: profileId, filename: "dup.bin",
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
    let excludingSelf = BrowserDownloadManager.reservedDestinationURLs(
      in: syntheticItems, excludingItemId: inProgressId)
    XCTAssertEqual(
      BrowserDownloadPath.uniqueDestinationURL(
        in: dir, filename: "DUP.BIN", excluding: excludingSelf
      ).lastPathComponent,
      "DUP.BIN", "excludingItemId に一致する自項目は予約衝突対象から除外される")
    XCTAssertEqual(
      BrowserDownloadPath.uniqueDestinationURL(
        in: dir, filename: "cancelled.bin", excluding: reserved
      ).lastPathComponent,
      "cancelled.bin", "キャンセル済み項目は予約扱いしない")
  }

  func assertNonHTTPRedirectPreservesInitialRetry(server: LocalLoopbackHTTPServer) throws {
    let (session, runtime) = try makeActiveSessionWithRuntime()
    defer { session.stop(flushingActiveTab: false) }
    let spy = BrowserNavigationPolicySpy(target: runtime)
    runtime.webView.navigationDelegate = spy
    defer {
      withExtendedLifetime(spy) {}
      if !runtime.isInvalidated { runtime.webView.navigationDelegate = runtime }
    }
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
}
