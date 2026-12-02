import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 未到達空タブにおける背景リダイレクト待機からのルール解除復帰（未コミットランタイム破棄＋新規再読込）を守る。
extension BrowserSessionTests {
  func assertUncommittedBackgroundRedirectRuleOffReloadsFreshRuntime(
    session: BrowserSession, tab2: BrowserTab, jumpURL: URL, extURL: URL
  ) throws {
    let uncommittedTab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertTrue(session.load(jumpURL))
    let oldRuntime = try XCTUnwrap(session.runtimes[uncommittedTab.id])
    XCTAssertFalse(oldRuntime.isInvalidated, "前提: 未到達タブのランタイムが生成されている")

    // 302 応答前に別タブへ移し、背景待機（hasUnderlyingPage == false）として捕捉させる。
    XCTAssertTrue(session.selectTab(tab2.id))
    pumpMain(
      until: {
        session.handoffStates[uncommittedTab.id]?.isPendingBackgroundRedirect == true
      }, timeout: 5, "未到達空タブの背景 302 リダイレクトを待機状態として捕捉する")
    let pending = try XCTUnwrap(session.handoffStates[uncommittedTab.id])
    XCTAssertFalse(pending.hasUnderlyingPage, "前提: 未到達タブの背景リダイレクトは裏ページ無し")
    XCTAssertEqual(pending.url, extURL)
    XCTAssertEqual(session.store.tab(id: uncommittedTab.id)?.url, extURL)

    // ルール OFF 後に復帰すると、旧未コミットランタイムを切り離し破棄して新ランタイムで extURL を読み込む。
    XCTAssertTrue(session.setExternalHandoffHost("localhost", enabled: false))
    defer { _ = session.setExternalHandoffHost("localhost", enabled: true) }
    XCTAssertTrue(session.selectTab(uncommittedTab.id))
    XCTAssertNil(session.activeHandoffState, "ルール OFF 復帰で背景待機カードを破棄する")
    XCTAssertTrue(oldRuntime.isInvalidated, "旧未コミットランタイムが detachUncommittedRuntimeIfNeeded で破棄される")
    let newRuntime = try XCTUnwrap(session.runtimes[uncommittedTab.id])
    XCTAssertFalse(newRuntime === oldRuntime, "復帰時に新規ランタイムへ差し替える")
    pumpMain(
      until: { session.runtimes[uncommittedTab.id]?.committedURL == extURL }, timeout: 5,
      "新ランタイムがルール解除後の実ページを読み込む")
  }
}
