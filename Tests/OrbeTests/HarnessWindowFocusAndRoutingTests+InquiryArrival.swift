import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 確認要求の到着で入力欄を畳むときの焦点退避（確認カードへは移さずホストへ退避する）を守る。
extension HarnessWindowFocusAndRoutingTests {
  /// 空の入力欄に焦点がある状態で許可要求が届くと、入力欄を畳んで焦点をホストへ退避し、確認カードへは移さない。
  /// 退避中の `1`→`Enter` は承認にならず、`Tab` で確認カードへ入れば同じ打鍵で承認できる。
  /// 要求がキー以外で解消されると、退避していた焦点は再マウントした入力欄へ戻る。
  ///
  /// 壊れると、打鍵の直前に裏で届いた許可要求を、入力欄へのつもりの打鍵がそのまま承認する。
  func testInquiryArrivalEvacuatesComposerFocusToHostSoTypedKeysDoNotApprove() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, body, stream, hub) = (env.wc, env.window, env.body, env.stream, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let approvalKeys = [NSEvent.key("1", []), NSEvent.key("\r", [])]

    // 1. 到着でホストへ退避し、確認カードのマウント後も焦点を確認カードへ移さない。
    window.makeFirstResponder(try awaitMountedComposer(stream: stream, window: window))
    hub.submitHuman("!permission arrival-first")
    let first = try Support.waitForPermission(in: hub, title: "arrival-first", sessionId: "s1")
    _ = try awaitMountedDockFocus(stream: stream, window: window)
    nextTurn()
    XCTAssertTrue(window.firstResponder === body.hostView, "入力欄の焦点はホストへ退避する")
    XCTAssertFalse(stream.showsComposerInput, "空の下書きで到着したら入力欄を畳む")
    XCTAssertEqual(stream.focusCoordinator.preferredRegion, .composer, "優先領域を確認カードへ移さない")

    for key in approvalKeys { deliverKeyDown(key, to: window) }
    XCTAssertTrue(
      hub.inquiries.contains { $0.id == first.id },
      "退避中の 1→Enter は承認しない（対は手順 3 の、確認カードに焦点がある場合の承認）")

    // 2. 許可要求がキー以外で解消されると、退避していた焦点を再マウントした入力欄へ戻す。
    try hub.answer(inquiryId: first.id, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.inquiries.isEmpty }, timeout: Support.timeout)
    _ = try awaitComposerLanding(
      stream: stream, window: window, "解消後はホストへ退避していた焦点を入力欄へ戻す")

    // 3. 再び入力欄から退避した後、Tab で確認カードへ入れば同じ打鍵で承認できる。
    hub.submitHuman("!permission arrival-second")
    let second = try Support.waitForPermission(in: hub, title: "arrival-second", sessionId: "s1")
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    nextTurn()
    XCTAssertTrue(window.firstResponder === body.hostView)
    deliverKeyDown(NSEvent.key("\t", []), to: window)
    XCTAssertTrue(window.firstResponder === dock, "ホストから Tab 1 打で確認カードへ入る")
    for key in approvalKeys { deliverKeyDown(key, to: window) }
    XCTAssertFalse(
      hub.inquiries.contains { $0.id == second.id }, "確認カードに焦点があれば 1→Enter で承認する")
  }
}
