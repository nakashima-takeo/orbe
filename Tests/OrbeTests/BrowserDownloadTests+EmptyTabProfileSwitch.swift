import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 空 `TODAY` タブの初回遷移未到達中にスペースのプロファイル変更（`setSpaceProfile`・`updateFreeSpace`・
/// `deleteProfile`）が走っても `startedFromEmptyTab` が引き継がれ、再読込後の応答ダウンロード完了で
/// 空タブへ完全復帰すること、および確定済み `TODAY` / `PINNED` タブは URL を維持する対を守る。
extension BrowserDownloadTests {
  func testEmptyTodayInitialDownloadPreservesRecoveryAcrossProfileSpaceChanges() throws {
    let dlRoute = LocalLoopbackHTTPServer.Route.response(
      status: "200 OK", contentType: "application/octet-stream",
      headers: [("Content-Disposition", "attachment; filename=\"rebound.bin\"")],
      body: Data("rebound".utf8))
    let server = try LocalLoopbackHTTPServer(responses: [
      "/set-profile-dl": .sequence([.hang, dlRoute]),
      "/update-space-dl": .sequence([.hang, dlRoute]),
      "/delete-active-dl": .sequence([.hang, dlRoute]),
      "/delete-bg-dl": .sequence([.hang, dlRoute]),
      "/pinned-dl": .sequence([.hang, dlRoute]),
      "/committed-dl": dlRoute,
      "/home": .html("<!doctype html><title>Home</title><p>stay</p>"),
    ])
    defer { server.stop() }

    let store = BrowserStore.inMemory(language: .ja)
    let session = BrowserSession(store: store)
    session.start(initialWorkspaceId: UUID())
    session.setBrowserOpen(true)
    defer { session.stop(flushingActiveTab: false) }

    var completedCount = 0
    session.downloadManager.onDownloadCompleted = { _ in completedCount += 1 }

    let profileA = store.profiles[0]
    let profileB = store.profiles[1]
    let freeSpace = try XCTUnwrap(store.freeSpaces.first { $0.profileId == profileA.id })
    XCTAssertTrue(session.selectSpace(.free(freeSpace.id)))

    // 1. setSpaceProfile: 未到達の空 TODAY タブでプロファイル切替後、2 回目の DL で空タブ完全復帰。
    try assertEmptyTabRecoversAfterProfileChange(
      session: session, server: server, path: "/set-profile-dl",
      completedCount: { completedCount },
      mutateProfile: {
        XCTAssertTrue(session.setSpaceProfile(freeSpace.id, profileId: profileB.id))
      })

    // 2. updateFreeSpace(profileId:): 自由スペースのプロファイル変更後も同様に空タブ完全復帰。
    try assertEmptyTabRecoversAfterProfileChange(
      session: session, server: server, path: "/update-space-dl",
      completedCount: { completedCount },
      mutateProfile: {
        XCTAssertNotNil(
          session.updateFreeSpace(
            freeSpace.id, name: freeSpace.name, icon: freeSpace.icon, profileId: profileA.id))
      })

    // 3. deleteProfile: アクティブ＋非アクティブ空 TODAY タブの双方が付け替え後も DL 完了で空タブ復帰。
    try assertDeleteProfilePreservesActiveAndBackgroundEmptyTabs(
      session: session, server: server, completedCount: { completedCount })

    // 4. 対照: 確定済み TODAY タブおよび PINNED タブはプロファイル変更後の DL で URL を消去しない。
    try assertCommittedTodayAndPinnedPreserveURLAfterProfileChange(
      session: session, server: server, spaceId: freeSpace.id,
      alternateProfileId: profileB.id, completedCount: { completedCount })
  }

  private func assertEmptyTabRecoversAfterProfileChange(
    session: BrowserSession, server: LocalLoopbackHTTPServer, path: String,
    completedCount: () -> Int, mutateProfile: () -> Void
  ) throws {
    let tab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertTrue(session.load(server.url(for: path)))
    let firstRuntime = try XCTUnwrap(session.runtimes[tab.id])
    XCTAssertTrue(firstRuntime.startedFromEmptyTab, "前提(\(path)): 初回遷移は空 TODAY タブ由来")
    pumpMain(until: { server.requestCount(for: path) >= 1 }, timeout: 5, "\(path): 1 回目保留要求到達")
    XCTAssertNil(firstRuntime.committedPage)

    let before = completedCount()
    mutateProfile()
    XCTAssertTrue(firstRuntime.isInvalidated, "\(path): 旧プロファイルのランタイムは破棄される")
    let rebuilt = try XCTUnwrap(session.runtimes[tab.id])
    XCTAssertTrue(rebuilt.startedFromEmptyTab, "\(path): 再生成ランタイムへ startedFromEmptyTab を引き継ぐ")

    pumpMain(
      until: {
        completedCount() == before + 1 && session.runtimes[tab.id] == nil && rebuilt.isInvalidated
      }, timeout: 8, "\(path): 再生成ランタイムの DL 完了後に空タブへ完全復帰する")
    XCTAssertNil(session.store.tab(id: tab.id)?.url, "\(path): 空タブ URL が nil へ戻る")
    XCTAssertEqual(session.store.tab(id: tab.id)?.title, "")
  }

  private func assertDeleteProfilePreservesActiveAndBackgroundEmptyTabs(
    session: BrowserSession, server: LocalLoopbackHTTPServer, completedCount: () -> Int
  ) throws {
    let store = session.store
    let survivor = store.profiles[0]
    let doomed = try XCTUnwrap(
      session.createProfile(name: "Doomed", color: .amber, mcpAllowed: false))
    let space = try XCTUnwrap(
      session.createFreeSpace(name: "DoomedSpace", icon: .globe, profileId: doomed.id))
    XCTAssertTrue(session.selectSpace(.free(space.id)))

    // 非アクティブ側（先に未到達遷移を起こしてから別タブへ離脱）＋アクティブ側の 2 枚を用意。
    let bgTab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertTrue(session.load(server.url(for: "/delete-bg-dl")))
    let bgOldRuntime = try XCTUnwrap(session.runtimes[bgTab.id])
    XCTAssertTrue(bgOldRuntime.startedFromEmptyTab)
    pumpMain(until: { server.requestCount(for: "/delete-bg-dl") >= 1 }, timeout: 5, "bg 1 回目保留到達")

    let activeTab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertTrue(session.load(server.url(for: "/delete-active-dl")))
    let activeOldRuntime = try XCTUnwrap(session.runtimes[activeTab.id])
    XCTAssertTrue(activeOldRuntime.startedFromEmptyTab)
    pumpMain(
      until: { server.requestCount(for: "/delete-active-dl") >= 1 }, timeout: 5, "active 1 回目保留到達")

    let beforeActive = completedCount()
    XCTAssertTrue(session.deleteProfile(doomed.id, reassigningTo: survivor.id))
    XCTAssertTrue(activeOldRuntime.isInvalidated)
    XCTAssertTrue(bgOldRuntime.isInvalidated)
    XCTAssertNil(session.runtimes[bgTab.id], "非アクティブタブは遅延 materialize のまま")

    pumpMain(
      until: { completedCount() == beforeActive + 1 && session.runtimes[activeTab.id] == nil },
      timeout: 8, "deleteProfile 後のアクティブ空タブが DL 完了で空タブ復帰する")
    XCTAssertNil(store.tab(id: activeTab.id)?.url)

    let beforeBg = completedCount()
    XCTAssertTrue(session.selectTab(bgTab.id))
    let bgRebuilt = try XCTUnwrap(session.runtimes[bgTab.id])
    XCTAssertTrue(bgRebuilt.startedFromEmptyTab, "非アクティブタブも transientEmptyTabIds 経由で引き継ぐ")
    pumpMain(
      until: {
        completedCount() == beforeBg + 1 && session.runtimes[bgTab.id] == nil
          && bgRebuilt.isInvalidated
      }, timeout: 8, "deleteProfile 後の非アクティブ空タブも次回アクティブ化の DL 完了で空タブ復帰する")
    XCTAssertNil(store.tab(id: bgTab.id)?.url)
  }

  private func assertCommittedTodayAndPinnedPreserveURLAfterProfileChange(
    session: BrowserSession, server: LocalLoopbackHTTPServer, spaceId: UUID,
    alternateProfileId: UUID, completedCount: () -> Int
  ) throws {
    XCTAssertTrue(session.selectSpace(.free(spaceId)))
    let homeURL = server.url(for: "/home")

    // 確定済み TODAY タブ: プロファイル変更後に DL しても URL を消去しない。
    let todayTab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertTrue(session.load(homeURL))
    let todayFirst = try XCTUnwrap(session.runtimes[todayTab.id])
    pumpMain(
      until: { todayFirst.committedURL == homeURL && !todayFirst.isLoading }, timeout: 6,
      "TODAY 確定済みページ読込")
    XCTAssertTrue(session.setSpaceProfile(spaceId, profileId: alternateProfileId))
    let todayRebuilt = try XCTUnwrap(session.runtimes[todayTab.id])
    XCTAssertFalse(todayRebuilt.startedFromEmptyTab, "確定済み TODAY タブは空タブ扱いしない")
    pumpMain(
      until: { todayRebuilt.committedURL == homeURL && !todayRebuilt.isLoading }, timeout: 6,
      "プロファイル変更後の再読込完了")
    let beforeTodayDL = completedCount()
    XCTAssertTrue(session.load(server.url(for: "/committed-dl")))
    pumpMain(until: { completedCount() == beforeTodayDL + 1 }, timeout: 8, "確定済み TODAY の DL 完了")
    XCTAssertEqual(session.store.tab(id: todayTab.id)?.url, homeURL, "確定済み TODAY の URL を維持する")

    // PINNED タブ: 未到達遷移中にプロファイル変更→DL しても PINNED URL を消去しない。
    let pinnedURL = server.url(for: "/pinned-dl")
    let pinnedTab = try XCTUnwrap(
      session.openTab(in: spaceId, section: .pinned, url: pinnedURL, activate: true))
    pumpMain(until: { server.requestCount(for: "/pinned-dl") >= 1 }, timeout: 5, "PINNED 1 回目保留到達")
    let originalProfileId = try XCTUnwrap(
      session.store.profiles.first { $0.id != alternateProfileId }?.id)
    let beforePinnedDL = completedCount()
    XCTAssertTrue(session.setSpaceProfile(spaceId, profileId: originalProfileId))
    let pinnedRebuilt = try XCTUnwrap(session.runtimes[pinnedTab.id])
    XCTAssertFalse(pinnedRebuilt.startedFromEmptyTab, "PINNED タブは空タブ復帰対象にしない")
    pumpMain(
      until: { completedCount() == beforePinnedDL + 1 && !pinnedRebuilt.isLoading }, timeout: 8,
      "PINNED タブのプロファイル変更後 DL 完了")
    XCTAssertEqual(
      session.store.tab(id: pinnedTab.id)?.url, pinnedURL, "PINNED タブの URL は消去されない")
  }
}
