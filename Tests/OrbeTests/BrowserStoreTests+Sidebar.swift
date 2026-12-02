import Foundation
import XCTest

@testable import Orbe

/// サイドバー・新タブ画面向けドメイン操作（`displayName` の表示名解決、`reopenableClosedTabs(limit:)` の
/// 可視範囲フィルタ、`reopenClosedTab(id:now:)` の指定 ID 復元と越境拒否）を本物 SQLite で守る。
///
/// 壊れると何が起きるか。ローカルスペース見出しに現在 workspace 名が反映されない、
/// 新タブの最近閉じたタブ一覧へ他 workspace の履歴が漏れる、あるいは履歴の 2 件目以降を
/// クリックしたときに誤ったタブが復元されたり他 workspace の履歴が越境復元されたりする。
extension BrowserStoreTests {
  /// 自由スペースは自身の名を返し、ローカルスペースは現在 workspace 一致かつ非空の `currentWorkspaceName` を
  /// 優先し、空白のみ・別 workspace・永続名空ではフォールバック名へ降りる。
  func testDisplayNameResolvesFreeAndLocalWithFallback() throws {
    let t0 = Self.baseTime
    let wsA = UUID()
    let wsB = UUID()
    let store = openStore(now: t0)
    let freeSpace = try XCTUnwrap(store.freeSpaces.first)
    let localA = try XCTUnwrap(store.setCurrentWorkspace(wsA, now: t0).value)
    let localB = try XCTUnwrap(store.setCurrentWorkspace(wsB, now: t0).value)

    XCTAssertEqual(store.displayName(for: freeSpace, fallbackLocalName: "Local"), freeSpace.name)

    _ = store.setCurrentWorkspace(wsB, name: "  orbe  ", now: t0)
    XCTAssertEqual(
      store.displayName(for: localB, fallbackLocalName: "Local"), "orbe",
      "現在 workspace のローカルスペースは trim 済みの currentWorkspaceName を優先する")
    XCTAssertEqual(
      store.displayName(for: localA, fallbackLocalName: "Local"), "Local",
      "現在でない workspace のローカルスペースへ currentWorkspaceName を誤適用しない")

    // 同一 workspace への name == nil 呼び出しは既存名を維持し、別 workspace / nil への切替時はリセットする。
    _ = store.setCurrentWorkspace(wsB, name: nil, now: t0)
    XCTAssertEqual(
      store.displayName(for: localB, fallbackLocalName: "Local"), "orbe",
      "同一 workspace への name == nil 再同期では既存表示名を維持する")
    _ = store.setCurrentWorkspace(wsA, name: nil, now: t0)
    XCTAssertEqual(store.currentWorkspaceName, "", "別 workspace への name == nil 切替で旧名をリセットする")
    XCTAssertEqual(
      store.displayName(for: localA, fallbackLocalName: "Local"), "Local",
      "別 workspace 切替後に旧 workspace 名が残留しない")

    _ = store.setCurrentWorkspace(wsB, name: "   ", now: t0)
    XCTAssertEqual(
      store.displayName(for: localB, fallbackLocalName: "Local"), "Local",
      "currentWorkspaceName が空白のみのときはフォールバックへ降りる")

    _ = store.setCurrentWorkspace(wsB, name: "keep", now: t0)
    store.updateCurrentWorkspaceState(id: nil, name: nil)
    XCTAssertEqual(store.currentWorkspaceName, "", "id == nil へのクリアでも表示名をリセットする")

    var namedLocal = localA
    namedLocal.name = "stored-name"
    XCTAssertEqual(
      store.displayName(for: namedLocal, fallbackLocalName: "Local"), "stored-name",
      "別 workspace でも永続名があればそれを返す")
  }

  /// `reopenableClosedTabs(limit:)` は生存自由スペースと現在 workspace ローカル由来の最新順だけを返し、
  /// `reopenClosedTab(id:now:)` は途中の指定 ID だけを元スペースへ復元して他 workspace ローカル ID は拒否する。
  func testReopenableClosedTabsFiltersScopeAndReopenByIdTargetsSpecificEntry() throws {
    let t0 = Self.baseTime
    let wsA = UUID()
    let wsB = UUID()

    let restoredId: UUID = try {
      let store = openStore(now: t0)
      let freeWork = store.freeSpaces[1]
      let localA = try XCTUnwrap(store.setCurrentWorkspace(wsA, now: t0).value)

      // 4 件を順に閉じる: free1 → localA1 → free2 → localB1（最新）。
      let free1 = try XCTUnwrap(
        store.openTab(in: freeWork.id, url: url("/free-1"), title: "F1", now: t0).value)
      XCTAssertTrue(
        store.closeTab(free1.id, recordClosed: true, now: t0.addingTimeInterval(1)).didPersist)

      let localA1 = try XCTUnwrap(
        store.openTab(in: localA.id, url: url("/local-a"), title: "LA", now: t0).value)
      XCTAssertTrue(
        store.closeTab(localA1.id, recordClosed: true, now: t0.addingTimeInterval(2)).didPersist)

      let free2 = try XCTUnwrap(
        store.openTab(in: freeWork.id, url: url("/free-2"), title: "F2", now: t0).value)
      XCTAssertTrue(
        store.closeTab(free2.id, recordClosed: true, now: t0.addingTimeInterval(3)).didPersist)

      let localB = try XCTUnwrap(store.setCurrentWorkspace(wsB, now: t0).value)
      let localB1 = try XCTUnwrap(
        store.openTab(in: localB.id, url: url("/local-b"), title: "LB", now: t0).value)
      XCTAssertTrue(
        store.closeTab(localB1.id, recordClosed: true, now: t0.addingTimeInterval(4)).didPersist)

      // wsB では localA1 を除外した最新順 [localB1, free2, free1] が返り、limit 境界も守る。
      let visibleInB = store.reopenableClosedTabs()
      XCTAssertEqual(
        visibleInB.map(\.url), [url("/local-b"), url("/free-2"), url("/free-1")],
        "他 workspace のローカル履歴を一覧から除外する")
      XCTAssertEqual(
        store.reopenableClosedTabs(limit: 2).map(\.url), [url("/local-b"), url("/free-2")])
      XCTAssertEqual(store.reopenableClosedTabs(limit: 0), [])
      XCTAssertEqual(store.reopenableClosedTabs(limit: -1), [])

      // wsA のローカル履歴 ID を wsB から直指定しても越境復元しない。
      let localAEntry = try XCTUnwrap(store.closedTabs.first { $0.url == url("/local-a") })
      XCTAssertNil(
        store.reopenClosedTab(id: localAEntry.id, now: t0.addingTimeInterval(10)).value ?? nil,
        "他 workspace ローカル履歴の ID 直指定は拒否する")
      XCTAssertNil(
        store.reopenClosedTab(id: 999_999, now: t0.addingTimeInterval(10)).value ?? nil,
        "存在しない ID は nil")

      // 最新ではない途中項目 free1 を ID 指定で復元すると、free1 だけが元スペースへ戻り他履歴は残る。
      let free1Entry = try XCTUnwrap(visibleInB.first { $0.url == url("/free-1") })
      let restored = try XCTUnwrap(
        store.reopenClosedTab(id: free1Entry.id, now: t0.addingTimeInterval(20)).value ?? nil)
      XCTAssertEqual(restored.url, url("/free-1"))
      XCTAssertEqual(restored.spaceId, freeWork.id)
      XCTAssertEqual(restored.section, .today)
      XCTAssertEqual(store.activeSpaceSelection, .free(freeWork.id))
      XCTAssertEqual(store.activeTabId(in: freeWork.id), restored.id)
      XCTAssertEqual(
        store.reopenableClosedTabs().map(\.url), [url("/local-b"), url("/free-2")],
        "指定 ID のみ履歴から除かれ他の履歴順序は保たれる")
      return restored.id
    }()

    // 1 代目の SQLite 接続解放後に再起動往復しても復元と残存履歴が永続一致する。
    let reopened = openStore(now: t0.addingTimeInterval(30))
    XCTAssertTrue(reopened.available, "再オープン時に排他ロック競合しない")
    _ = reopened.setCurrentWorkspace(wsB, now: t0.addingTimeInterval(30))
    XCTAssertEqual(reopened.reopenableClosedTabs().map(\.url), [url("/local-b"), url("/free-2")])
    XCTAssertEqual(reopened.tab(id: restoredId)?.url, url("/free-1"))
  }

  // MARK: - 履歴隔離・workspace 状態整合・初回言語同期

  /// `setSpaceProfile` と `deleteProfile` は付け替え対象スペースの `closed_tabs` 履歴を
  /// メモリ・DB 双方から同一トランザクションで消去し、対象外スペースの履歴は維持する。
  func testSetSpaceProfileAndDeleteProfilePurgeClosedTabsInReassignedSpaces() throws {
    let t0 = Self.baseTime
    let keptURL = url("/kept-work")
    let setProfileURL = url("/private-set")
    let deletedProfileURL = url("/private-del")

    do {
      let store = openStore(now: t0)
      let personal = store.profiles[0]
      let work = store.profiles[1]
      let extraPrivate = try XCTUnwrap(
        store.createProfile(name: "secret", color: .amber, mcpAllowed: false, now: t0).value)
      let personalSpace = store.freeSpaces[0]
      let workSpace = store.freeSpaces[1]
      let secretSpace = try XCTUnwrap(
        store.createFreeSpace(name: "秘密", icon: .globe, profileId: extraPrivate.id, now: t0).value
      )

      let tKeep = try XCTUnwrap(
        store.openTab(in: workSpace.id, url: keptURL, title: "Work", now: t0).value)
      let tSet = try XCTUnwrap(
        store.openTab(in: personalSpace.id, url: setProfileURL, title: "Set", now: t0).value)
      let tDel = try XCTUnwrap(
        store.openTab(in: secretSpace.id, url: deletedProfileURL, title: "Del", now: t0).value)
      XCTAssertTrue(store.closeTab(tKeep.id, recordClosed: true, now: t0).didPersist)
      XCTAssertTrue(store.closeTab(tSet.id, recordClosed: true, now: t0).didPersist)
      XCTAssertTrue(store.closeTab(tDel.id, recordClosed: true, now: t0).didPersist)

      XCTAssertTrue(store.setSpaceProfile(personalSpace.id, profileId: work.id).didPersist)
      XCTAssertFalse(store.closedTabs.contains { $0.url == setProfileURL })
      XCTAssertTrue(store.closedTabs.contains { $0.url == keptURL })
      XCTAssertTrue(store.closedTabs.contains { $0.url == deletedProfileURL })

      XCTAssertTrue(
        store.deleteProfile(extraPrivate.id, reassigningTo: personal.id, now: t0).didPersist)
      XCTAssertEqual(store.closedTabs.map(\.url), [keptURL])
    }

    let reopened = openStore(now: t0.addingTimeInterval(10))
    XCTAssertEqual(reopened.closedTabs.map(\.url), [keptURL], "DB 側でも対象スペース履歴が消去済み")
  }

  /// `setCurrentWorkspace` の DB 失敗時に `currentWorkspaceId` / `currentWorkspaceName` がズレず、
  /// `removeLocalSpace(for:)` で現在 workspace を削除すると ID と表示名の両方がリセットされる。
  func testSetCurrentWorkspaceFailureDoesNotSkewNameAndRemoveLocalSpaceClearsState() throws {
    let wsA = UUID()
    let wsFail = UUID()
    do {
      let seeded = openStore()
      _ = seeded.setCurrentWorkspace(wsA, name: "alpha", now: Self.baseTime)
    }

    let rawDB = try rawDatabase()
    try rawDB.exec(
      """
      PRAGMA foreign_keys = ON;
      CREATE TRIGGER block_local_insert BEFORE INSERT ON spaces
      WHEN NEW.kind = 'local'
      BEGIN SELECT RAISE(ABORT, 'blocked'); END;
      """)
    let loaded = try BrowserDatabase.loadOrSeed(rawDB, language: .ja, now: Self.baseTime)
    let store = BrowserStore(
      opening: .opened(
        BrowserDatabase.Opened(
          database: BrowserDatabase(rawDB), memory: loaded.memory,
          seededFreeSpaces: loaded.seededFreeSpaces)))

    XCTAssertTrue(store.setCurrentWorkspace(wsA, name: "alpha", now: Self.baseTime).didSucceed)
    let failed = store.setCurrentWorkspace(wsFail, name: "broken", now: Self.baseTime)
    XCTAssertFalse(failed.didSucceed, "ローカルスペース作成失敗時は .failed")
    XCTAssertEqual(store.currentWorkspaceId, wsA, "失敗時に currentWorkspaceId を進めない")
    XCTAssertEqual(store.currentWorkspaceName, "alpha", "失敗時に currentWorkspaceName だけズレない")

    XCTAssertTrue(store.removeLocalSpace(for: wsA).didPersist)
    XCTAssertNil(store.currentWorkspaceId, "現在 WS のローカルスペース削除で ID をクリア")
    XCTAssertEqual(store.currentWorkspaceName, "", "現在 WS のローカルスペース削除で表示名もクリア")
  }

  /// 初回シード直後の `syncDefaultFreeSpaceNames(to:)` は未変更の既定自由スペース 3 種だけを
  /// 確定言語へ 1 Tx で永続同期し、改名済みスペースと既存 DB 再起動後には触れない。
  func testSyncDefaultFreeSpaceNamesUpdatesUnmodifiedOnlyAndSkipsExistingDB() throws {
    let t0 = Self.baseTime
    do {
      let store = openStore(language: .en, now: t0)
      XCTAssertEqual(
        store.freeSpaces.map(\.name),
        [
          L10n.string(.browserDefaultSpacePersonal, .en),
          L10n.string(.browserDefaultSpaceWork, .en),
          L10n.string(.browserDefaultSpaceResearch, .en),
        ])

      let renamedId = store.freeSpaces[1].id
      XCTAssertTrue(store.updateFreeSpace(renamedId, name: "Custom", icon: .briefcase).didPersist)
      XCTAssertTrue(store.syncDefaultFreeSpaceNames(to: .ja).didPersist)
      XCTAssertEqual(
        store.freeSpaces.map(\.name),
        [
          L10n.string(.browserDefaultSpacePersonal, .ja),
          "Custom",
          L10n.string(.browserDefaultSpaceResearch, .ja),
        ])
      XCTAssertTrue(store.syncDefaultFreeSpaceNames(to: .en).didSucceed)
      XCTAssertEqual(
        store.freeSpaces.map(\.name),
        [
          L10n.string(.browserDefaultSpacePersonal, .ja),
          "Custom",
          L10n.string(.browserDefaultSpaceResearch, .ja),
        ], "初回同期完了後は同一起動内の再呼び出しでも上書きしない")
    }

    let reopened = openStore(language: .en, now: t0.addingTimeInterval(60))
    let expected = [
      L10n.string(.browserDefaultSpacePersonal, .ja),
      "Custom",
      L10n.string(.browserDefaultSpaceResearch, .ja),
    ]
    XCTAssertEqual(reopened.freeSpaces.map(\.name), expected)
    XCTAssertTrue(reopened.syncDefaultFreeSpaceNames(to: .en).didSucceed)
    XCTAssertEqual(reopened.freeSpaces.map(\.name), expected, "非シード起動後は既定スペース名を変更しない")
  }

  /// `reopenableClosedTabs` と `reopenClosedTab` は現在スペースと同一プロファイル由来の履歴だけを対象とし、
  /// 別プロファイル履歴は非露出かつ非消去で、元プロファイルのスペースへ戻れば復元できる。
  func testReopenableClosedTabsAndReopenIsolateProfilesWithoutDeletingHistory() throws {
    let t0 = Self.baseTime
    let wsA = UUID()
    let wsB = UUID()
    let store = openStore(now: t0)
    let freePersonal = store.freeSpaces[0]
    let freeWork = store.freeSpaces[1]
    let freeResearch = store.freeSpaces[2]
    let localOther = try XCTUnwrap(store.setCurrentWorkspace(wsB, now: t0).value)
    let localCurrent = try XCTUnwrap(store.setCurrentWorkspace(wsA, now: t0).value)

    func openAndClose(_ spaceId: UUID, path: String, offset: TimeInterval) throws {
      let tab = try XCTUnwrap(
        store.openTab(in: spaceId, url: url(path), title: path, activate: false, now: t0).value)
      XCTAssertTrue(
        store.closeTab(tab.id, recordClosed: true, now: t0.addingTimeInterval(offset)).didPersist)
    }

    try openAndClose(localOther.id, path: "/other-local", offset: 1)
    try openAndClose(freeWork.id, path: "/work", offset: 2)
    try openAndClose(freeResearch.id, path: "/research", offset: 3)
    try openAndClose(localCurrent.id, path: "/current-local", offset: 4)
    try openAndClose(freePersonal.id, path: "/private", offset: 5)

    // work 所属（.local / 仕事）では personal 履歴が露出せず ID 直指定も拒否される。
    XCTAssertEqual(store.activeSpaceSelection, .local)
    XCTAssertEqual(
      store.reopenableClosedTabs().map(\.url),
      [url("/current-local"), url("/research"), url("/work")],
      "別プロファイルと他 workspace ローカルの履歴は露出しない")
    let privateEntry = try XCTUnwrap(store.closedTabs.first { $0.url == url("/private") })
    XCTAssertNil(
      store.reopenClosedTab(id: privateEntry.id, now: t0.addingTimeInterval(10)).value ?? nil,
      "別プロファイル履歴の ID 直指定は拒否する")

    // work 履歴をすべて復元した後の追加 reopen は nil で、personal スペースへ強制切替しない。
    XCTAssertEqual(
      store.reopenClosedTab(now: t0.addingTimeInterval(11)).value??.url, url("/current-local"))
    XCTAssertEqual(
      store.reopenClosedTab(now: t0.addingTimeInterval(12)).value??.url, url("/research"))
    XCTAssertEqual(store.reopenClosedTab(now: t0.addingTimeInterval(13)).value??.url, url("/work"))
    XCTAssertNil(store.reopenClosedTab(now: t0.addingTimeInterval(14)).value ?? nil)
    XCTAssertEqual(store.activeSpaceSelection, .free(freeWork.id))
    XCTAssertTrue(
      store.closedTabs.contains { $0.id == privateEntry.id }, "他プロファイル履歴は消去せず保持する")

    // personal 所属スペースへ戻ると personal 履歴が再び対象となり元スペースへ復元できる。
    XCTAssertTrue(store.selectSpace(.free(freePersonal.id)).didPersist)
    XCTAssertEqual(store.reopenableClosedTabs().map(\.url), [url("/private")])
    let restored = try XCTUnwrap(
      store.reopenClosedTab(now: t0.addingTimeInterval(15)).value ?? nil)
    XCTAssertEqual(restored.url, url("/private"))
    XCTAssertEqual(restored.spaceId, freePersonal.id)
    XCTAssertEqual(store.activeSpaceSelection, .free(freePersonal.id))
  }

  /// `updateFreeSpace` の名前・アイコン・プロファイル変更は 1 トランザクションで原子化され、
  /// 不在プロファイルは拒否し、`closed_tabs` 削除段の失敗時は先行 `UPDATE spaces` ごと完全ロールバックする。
  func testUpdateFreeSpaceProfileChangeIsAtomicAndRollsBackOnClosedTabsDeleteFailure() throws {
    let t0 = Self.baseTime
    let targetId: UUID
    let otherId: UUID
    let origProfileId: UUID
    let nextProfileId: UUID
    let keptURL = URL(string: "https://other-space.example/keep")!
    do {
      let seeded = openStore(language: .ja, now: t0)
      (targetId, otherId) = (seeded.freeSpaces[0].id, seeded.freeSpaces[1].id)
      origProfileId = seeded.freeSpaces[0].profileId
      nextProfileId = try XCTUnwrap(seeded.profiles.first { $0.id != origProfileId }).id
      let tabA = try XCTUnwrap(
        seeded.openTab(
          in: targetId, section: .today, url: URL(string: "https://target.example/c")!,
          title: "Target", activate: false, now: t0
        ).value)
      let tabB = try XCTUnwrap(
        seeded.openTab(
          in: otherId, section: .today, url: keptURL, title: "Other", activate: false, now: t0
        ).value)
      XCTAssertTrue(seeded.closeTab(tabA.id, recordClosed: true, now: t0).didPersist)
      XCTAssertTrue(seeded.closeTab(tabB.id, recordClosed: true, now: t0).didPersist)
    }

    let rawDB = try rawDatabase()
    try rawDB.exec(
      """
      PRAGMA foreign_keys = ON;
      CREATE TRIGGER block_closed_tabs_delete BEFORE DELETE ON closed_tabs
      BEGIN SELECT RAISE(ABORT, 'blocked-closed-delete'); END;
      """)
    let loaded = try BrowserDatabase.loadOrSeed(rawDB, language: .ja, now: t0)
    let store = BrowserStore(
      opening: .opened(
        BrowserDatabase.Opened(
          database: BrowserDatabase(rawDB), memory: loaded.memory,
          seededFreeSpaces: loaded.seededFreeSpaces)))
    let origName = try XCTUnwrap(store.space(id: targetId)?.name)
    let origIcon = try XCTUnwrap(store.space(id: targetId)?.icon)

    XCTAssertFalse(
      store.updateFreeSpace(targetId, name: "Bad", icon: .star, profileId: UUID()).didSucceed)
    XCTAssertFalse(
      store.updateFreeSpace(targetId, name: "Partial", icon: .star, profileId: nextProfileId)
        .didSucceed)
    XCTAssertEqual(store.space(id: targetId)?.name, origName, "失敗時は名前を部分更新しない")
    XCTAssertEqual(store.space(id: targetId)?.icon, origIcon, "失敗時はアイコンを部分更新しない")
    XCTAssertEqual(store.space(id: targetId)?.profileId, origProfileId, "失敗時はプロファイルも戻す")
    XCTAssertEqual(store.closedTabs.count, 2)
    let dbName = try rawDB.select(
      "SELECT name FROM spaces WHERE id = ?", [.text(targetId.uuidString)]
    ) { $0.text(at: 0) ?? "" }.first
    XCTAssertEqual(dbName, origName, "DB 側も先行 UPDATE spaces がロールバックされている")

    try rawDB.exec("DROP TRIGGER block_closed_tabs_delete;")
    XCTAssertTrue(
      store.updateFreeSpace(targetId, name: "Updated", icon: .star, profileId: nextProfileId)
        .didPersist)
    XCTAssertEqual(store.space(id: targetId)?.name, "Updated")
    XCTAssertEqual(store.space(id: targetId)?.icon, .star)
    XCTAssertEqual(store.space(id: targetId)?.profileId, nextProfileId)
    XCTAssertEqual(store.closedTabs.map(\.url), [keptURL], "対象スペースの閉じた履歴のみ消去する")
  }
}
