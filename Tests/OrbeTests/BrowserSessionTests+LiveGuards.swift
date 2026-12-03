import Foundation
import XCTest

@testable import Orbe

/// `BrowserSession` における LIVE の非永続・`TODAY` / 閉じたタブ履歴の非汚染、
/// 稼働中閉鎖記憶の停止後削除による維持、通常別オリジン脱出、および `deleteProfile` 時の LIVE ランタイム解放を守る。
extension BrowserLiveIntegrationTests {
  @MainActor
  func testStoppedTransitionAndManualCloseKeepTodayAndClosedHistoryCleanAndPreserveRuntime() throws
  {
    let fx = makeSession()
    let (session, monitor, wsId) = (fx.session, fx.monitor, fx.workspaceId)
    let localSpace = try XCTUnwrap(session.store.currentLocalSpace)
    var autoOpenIds: [UUID] = []
    session.onRequestLiveAutoOpen = { autoOpenIds.append($0.id) }

    monitor.emit([try server(port: 5173)])
    let entry = try XCTUnwrap(session.liveStore.entries(for: wsId).first)
    XCTAssertEqual(autoOpenIds, [entry.id])

    session.setBrowserOpen(true)
    XCTAssertNotNil(session.selectLiveEntry(entry.id))
    let runtimeBeforeStop = try XCTUnwrap(session.runtimes[entry.id])
    XCTAssertTrue(session.store.tabs(in: localSpace.id).isEmpty)

    // 稼働 → 停止遷移しても TODAY タブ・閉じたタブ履歴を増やさず、閲覧中ランタイムを保持する。
    monitor.emit([])
    let stopped = try XCTUnwrap(session.liveStore.entry(id: entry.id, in: wsId))
    XCTAssertFalse(stopped.isRunning)
    XCTAssertTrue(session.store.tabs(in: localSpace.id).isEmpty, "停止遷移で TODAY タブを残さない")
    XCTAssertTrue(session.store.closedTabs.isEmpty, "停止遷移で閉じたタブ履歴を汚さない")
    XCTAssertTrue(
      session.runtimes[entry.id] === runtimeBeforeStop, "停止しても閲覧中 LIVE ランタイムを破棄しない")

    // 再起動時は稼働表示へ復帰するのみで既存ランタイムを強制破棄しない。
    monitor.emit([try server(port: 5173)])
    XCTAssertTrue(try XCTUnwrap(session.liveStore.entry(id: entry.id, in: wsId)).isRunning)
    XCTAssertTrue(session.runtimes[entry.id] === runtimeBeforeStop)

    // TODAY 一括整理・12 時間自動整理は LIVE エントリとランタイムへ影響しない。
    _ = session.clearTodayTabs(in: localSpace.id)
    _ = session.sweepExpiredTodayTabs(now: Date().addingTimeInterval(60 * 60 * 24))
    XCTAssertEqual(session.liveStore.entries(for: wsId).count, 1)
    XCTAssertTrue(session.runtimes[entry.id] === runtimeBeforeStop)

    // 稼働中閉鎖 → 停止 → 一覧削除の順でも、閉じたタブ履歴は増えず手動閉鎖記憶は消えない。
    XCTAssertNotNil(session.closeRunningLiveEntry(entry.id))
    XCTAssertTrue(session.store.closedTabs.isEmpty)
    monitor.emit([])
    XCTAssertNotNil(session.removeStoppedLiveEntry(entry.id))
    XCTAssertTrue(session.store.closedTabs.isEmpty)
    XCTAssertTrue(session.liveStore.isManuallyClosed(entry.endpointKey))

    autoOpenIds.removeAll()
    monitor.emit([try server(port: 5173)])
    XCTAssertTrue(autoOpenIds.isEmpty, "稼働中閉鎖済みのポートは停止削除→再起動後も再自動オープンしない")
  }

  @MainActor
  func testLoadNormalCrossOriginEscapesToTodayAndDeleteProfileDetachesLiveRuntime() throws {
    let fx = makeSession()
    let (session, monitor, wsId) = (fx.session, fx.monitor, fx.workspaceId)
    let localSpace = try XCTUnwrap(session.store.currentLocalSpace)
    let pinnedURL = try XCTUnwrap(URL(string: "https://developer.apple.com/swift"))
    let pinned = try XCTUnwrap(
      session.openTab(in: localSpace.id, section: .pinned, url: pinnedURL, activate: true))

    monitor.emit([try server(port: 5174)])
    let entry = try XCTUnwrap(session.liveStore.entries(for: wsId).first)
    session.setBrowserOpen(true)
    XCTAssertNotNil(session.selectLiveEntry(entry.id))

    // 外部転送未登録の通常別オリジン URL でも LIVE から新規 TODAY タブへ脱出し PINNED を傷つけない。
    let externalDoc = try XCTUnwrap(URL(string: "https://example.com/guide"))
    XCTAssertTrue(session.load(externalDoc))
    XCTAssertNil(session.activeLiveEntry)
    let escaped = try XCTUnwrap(session.activeStandardTab)
    XCTAssertEqual(escaped.section, .today)
    XCTAssertEqual(escaped.url, externalDoc)
    XCTAssertNotEqual(escaped.id, pinned.id)
    XCTAssertEqual(session.store.tab(id: pinned.id)?.url, pinnedURL)
    XCTAssertNil(session.activeHandoffState)
    XCTAssertNotNil(session.runtimes[escaped.id])

    // プロファイル削除時はローカルスペースの LIVE ランタイムも解放され、付け替え先プロファイルで再生成される。
    XCTAssertNotNil(session.selectLiveEntry(entry.id))
    let oldProfileId = localSpace.profileId
    let fallbackProfile = try XCTUnwrap(
      session.store.profiles.first { $0.id != oldProfileId })
    let oldRuntime = try XCTUnwrap(session.runtimes[entry.id])
    XCTAssertEqual(oldRuntime.profileId, oldProfileId)

    XCTAssertTrue(session.deleteProfile(oldProfileId, reassigningTo: fallbackProfile.id))
    let recreatedRuntime = try XCTUnwrap(session.runtimes[entry.id])
    XCTAssertFalse(recreatedRuntime === oldRuntime, "旧プロファイルの LIVE ランタイムを破棄して起こし直す")
    XCTAssertEqual(recreatedRuntime.profileId, fallbackProfile.id)
  }
}
