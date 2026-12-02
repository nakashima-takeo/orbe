import XCTest

@testable import Orbe

/// 左の列の幅と開閉、ソース管理のグラフの枠の高さ、PR のパネルの変更ファイルのツリーかリストかの記憶——app-state から
/// 起こし、幅の範囲と高さの下限を守り、ドラッグの終わり・標準の幅へ戻す操作・開閉・ツリーかリストかの選択で書き戻す。
/// 読めない値は既定へ、範囲外の幅は近い方の端に収め、app-state の他の項目を巻き込まない。
///
/// 壊れると何が起きるか。再起動で幅と開閉、引いたグラフの枠の高さ、PR のパネルのツリーかリストかが戻らない。
/// 壊れた幅で app-state 全体が読めなくなり UI 言語まで消える。範囲の外に広げた幅が残り、左の列の右の本体が潰れる。
@MainActor
final class EditorSidebarStateTests: OrbeTestCase {
  func testCommitAndToggleWriteBackAndLoadedReadsThem() {
    let state = EditorSidebarState.loaded()
    XCTAssertEqual(state.width, 264, "記録が無ければ標準の幅")
    XCTAssertTrue(state.isOpen, "記録が無ければ開")
    state.setWidth(300)
    XCTAssertEqual(AppStatePersistence.load()?.editorSidebar, nil, "ドラッグ中は書かない")
    state.commit()
    XCTAssertEqual(
      AppStatePersistence.load()?.editorSidebar,
      EditorSidebarRecord(
        width: 300, isOpen: true, graphHeight: 198,
        pullRequestFilesAsTree: true))
    state.setOpen(false)
    XCTAssertEqual(
      AppStatePersistence.load()?.editorSidebar,
      EditorSidebarRecord(
        width: 300, isOpen: false, graphHeight: 198,
        pullRequestFilesAsTree: true))

    let reloaded = EditorSidebarState.loaded()
    XCTAssertEqual(reloaded.width, 300)
    XCTAssertFalse(reloaded.isOpen)
  }

  /// グラフの枠の高さは引いている間は書かず、離したときに書き戻して、再起動でも同じ高さ。下限（見出し＋3 行）を守り、
  /// 読めない・下限未満の記録は既定（見出し＋8 行）に倒す。
  func testTheGraphHeightKeepsTheFloorIsWrittenOnReleaseAndReloads() {
    let state = EditorSidebarState.loaded()
    XCTAssertEqual(state.graphHeight, 198, "記録が無ければ既定")
    state.setGraphHeight(40)
    XCTAssertEqual(state.graphHeight, 88, "下限")
    state.setGraphHeight(260.4)
    XCTAssertEqual(state.graphHeight, 260, "整数に丸める")
    XCTAssertNil(AppStatePersistence.load()?.editorSidebar, "引いている間は書かない")
    state.commit()
    XCTAssertEqual(EditorSidebarState.loaded().graphHeight, 260, "再起動でも同じ高さ")

    AppStatePersistence.save(AppStateFile(editorSidebar: EditorSidebarRecord(graphHeight: 30)))
    XCTAssertEqual(EditorSidebarState.loaded().graphHeight, 198, "下限未満は既定")
  }

  func testWidthKeepsTheRangeAndRounds() {
    let state = EditorSidebarState()
    state.setWidth(100)
    XCTAssertEqual(state.width, 180, "下限")
    state.setWidth(900)
    XCTAssertEqual(state.width, 480, "上限")
    state.setWidth(200.4)
    XCTAssertEqual(state.width, 200, "整数に丸める")
    state.setWidth(.nan)
    XCTAssertEqual(state.width, 264, "NaN は標準の幅")
    XCTAssertEqual(EditorSidebarState(width: 600).width, 480, "作るときも範囲に収める")
  }

  /// 標準の幅へ戻す操作は、その場で書き戻す（ドラッグの終わりを待たない）。
  func testResetWidthWritesTheStandardWidthBack() {
    let state = EditorSidebarState.loaded()
    state.setWidth(400)
    state.commit()
    state.resetWidth()
    XCTAssertEqual(state.width, 264)
    XCTAssertEqual(EditorSidebarState.loaded().width, 264, "再起動でも標準の幅")
  }

  func testUnreadableOrOutOfRangeRecordsFallBackWithoutLosingTheFile() throws {
    try Data(#"{"preferredLanguage":"ja","editorSidebar":"garbage"}"#.utf8).write(
      to: appStateFile())
    XCTAssertEqual(AppStatePersistence.load()?.preferredLanguage, "ja", "他の項目は生きる")
    XCTAssertEqual(
      AppStatePersistence.load()?.editorSidebar, EditorSidebarRecord(), "読めない記録は全 field nil")
    let garbage = EditorSidebarState.loaded()
    XCTAssertEqual(garbage.width, 264)
    XCTAssertTrue(garbage.isOpen)

    AppStatePersistence.save(
      AppStateFile(editorSidebar: EditorSidebarRecord(width: 12, isOpen: nil)))
    let narrow = EditorSidebarState.loaded()
    XCTAssertEqual(narrow.width, 180, "下限未満は下限")
    XCTAssertTrue(narrow.isOpen, "開閉の欠落は開")

    AppStatePersistence.save(AppStateFile(editorSidebar: EditorSidebarRecord(width: 700)))
    XCTAssertEqual(EditorSidebarState.loaded().width, 480, "上限を超えれば上限")
  }

  func testUnpersistedStateNeverWrites() {
    let state = EditorSidebarState(width: 200, isOpen: false)
    state.commit()
    state.setOpen(true)
    XCTAssertNil(AppStatePersistence.load(), "配られていない既定の状態（テスト・preview）は書かない")
  }

  /// PR のパネルの変更ファイルのツリーかリストかは、選べば書き戻し、再起動でも戻る。記録に無ければツリー。
  func testThePullRequestFilesViewIsRememberedAndDefaultsToTheTree() {
    XCTAssertTrue(EditorSidebarState.loaded().pullRequestFilesAsTree, "記録に無ければツリー")
    EditorSidebarState.loaded().setPullRequestFilesAsTree(false)
    XCTAssertFalse(EditorSidebarState.loaded().pullRequestFilesAsTree, "再起動でも戻る")
  }
}
