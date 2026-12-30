import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension HarnessWindowFocusAndRoutingTests {
  func testInspectSessionFlushPreservesStreamAnchorAndProtectsStreamOther() throws {
    let env = try makeLiveHarnessWindow(withWorkerAgent: true)
    let (wc, window, _, body, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    _ = try awaitMountedComposer(stream: stream, window: window)
    _ = try awaitRegionAnchor(.stream, stream: stream, window: window)

    let askLine = try makeSingleOptionAskLine(question: "親確認", header: "親")
    let permS2Line = try Support.toolLine(
      "Agent", ["agent": "worker", "prompt": "!permission s2-anchor-perm"])
    hub.submitHuman("\(askLine)\n\(permS2Line)")
    let permS2 = try Support.waitForPermission(in: hub, title: "s2-anchor-perm")
    pumpMain(
      until: { stream.inquiries.count == 2 && stream.sessions.contains { $0.id == "s2" } },
      timeout: Support.timeout)
    let questionId = try XCTUnwrap(stream.inquiries.first { !$0.isPermission }?.id)

    stream.inspectSession("s2")
    flush(window)
    nextTurn()
    flush(window)
    XCTAssertNotNil(
      stream.focusCoordinator.anchorView(for: .stream),
      "inspectSession(\"s2\")＋flush 後に .stream アンカーが nil へ消失しない")
    XCTAssertNotNil(stream.focusCoordinator.anchorView(for: .stream)?.window)

    stream.inspectSession(nil)
    flush(window)
    stream.inspectSession("s2")
    flush(window)
    nextTurn()
    flush(window)
    let streamAnchor = try awaitRegionAnchor(.stream, stream: stream, window: window)
    let streamOther = makeRegionOtherView(matching: streamAnchor, in: env.host)
    defer { streamOther.removeFromSuperview() }
    XCTAssertEqual(
      stream.focusCoordinator.otherResponderRegion(streamOther, in: env.host), .stream,
      "inspectSession＋flush 後もストリーム領域を正確に判別できる")

    window.makeFirstResponder(streamOther)
    try hub.answer(inquiryId: questionId, with: .question(answers: ["A"]))
    pumpMain(until: { stream.inquiries.count == 1 }, timeout: Support.timeout)
    flush(window)
    XCTAssertTrue(
      window.firstResponder === streamOther,
      "inspectSession＋flush 後の問い合わせ交代でストリーム領域 .other を保護する")

    try hub.answer(inquiryId: permS2.id, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.inquiries.isEmpty }, timeout: Support.timeout)
    flush(window)
    XCTAssertTrue(
      window.firstResponder === streamOther,
      "inspectSession＋flush 後の問い合わせ全解消でストリーム領域 .other を保護する")
  }

  func testInquiryIdSwitchCrossingPreservesDockOtherReference() throws {
    let env = try makeLiveHarnessWindow(withWorkerAgent: true)
    let (wc, window, _, _, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let ask1 = try makeSingleOptionAskLine(question: "質問 1", header: "問 1")
    let ask2 = try makeSingleOptionAskLine(question: "質問 2", header: "問 2")
    let childAsk = try Support.toolLine("Agent", ["agent": "worker", "prompt": ask2])
    hub.submitHuman("\(ask1)\n\(childAsk)")
    pumpMain(until: { stream.inquiries.count == 2 }, timeout: Support.timeout)

    stream.inquiryDock.selectSingleOption(at: 1, focusOtherIfSelected: false)
    _ = try awaitMountedDockOther(stream: stream, window: window)

    let firstId = try XCTUnwrap(stream.inquiryDock.activeInquiryId)
    stream.inquiryDock.cycleInquiry(delta: 1)
    let secondId = try XCTUnwrap(stream.inquiryDock.activeInquiryId)
    XCTAssertNotEqual(firstId, secondId)
    stream.inquiryDock.selectSingleOption(at: 1, focusOtherIfSelected: false)
    _ = try awaitMountedDockOther(stream: stream, window: window)

    for expectedId in [firstId, secondId, firstId] {
      stream.inquiryDock.cycleInquiry(delta: 1)
      XCTAssertEqual(stream.inquiryDock.activeInquiryId, expectedId)
      flush(window)
      nextTurn()
      flush(window)
      XCTAssertNotNil(
        stream.focusCoordinator.dockOtherTextView,
        ".id(inquiry.id) 切替＋flush 直後も dockOtherTextView が nil へ消失しない")
      let other = try awaitMountedDockOther(stream: stream, window: window)
      XCTAssertTrue(window.makeFirstResponder(other))
      XCTAssertEqual(
        stream.focusCoordinator.activeFocus, .dockOther,
        ".id(inquiry.id) 切替交差後も dockOtherTextView が有効な実フォーカス先として機能する")
    }
  }

  func testWeakViewListCrossingUpdateDismantleWindowPriorityAndPruning() throws {
    verifyCrossingOrderForAllRegisteredSlots()
    verifyWindowPriorityActiveFocusPreservationAndDeadPruning()
    try verifyRepresentableUpdateRebindsOnlyOnTargetChange()
  }

  private func verifyCrossingOrderForAllRegisteredSlots() {
    let coord = HarnessFocusCoordinator()
    let metrics = MessageTextView.Metrics(
      font: .systemFont(ofSize: 13), height: 22, lineHeight: 22, leading: 0, trailing: 0)

    for region in HarnessFocusCoordinator.ContentRegion.allCases {
      let anchorA = HarnessFocusRegionAnchorView()
      let anchorB = HarnessFocusRegionAnchorView()
      coord.registerRegionAnchor(anchorA, for: region)
      coord.registerRegionAnchor(anchorB, for: region)
      coord.registerRegionAnchor(anchorB, for: region)
      coord.registerRegionAnchor(anchorA, for: region)
      coord.unregisterRegionAnchor(anchorA, for: region)
      XCTAssertTrue(
        coord.anchorView(for: region) === anchorB,
        "領域 \(region) の交差後に新アンカー B が残る")
      coord.unregisterRegionAnchor(anchorB, for: region)
      XCTAssertNil(coord.anchorView(for: region))
    }

    let compA = MessageTextView(metrics: metrics)
    let compB = MessageTextView(metrics: metrics)
    coord.registerComposer(compA)
    coord.registerComposer(compB)
    coord.registerComposer(compB)
    coord.registerComposer(compA)
    coord.unregisterComposer(compA)
    XCTAssertTrue(coord.composerTextView === compB, "composer 交差後に新ビュー B が残る")

    let dockA = HarnessInquiryFocusView()
    let dockB = HarnessInquiryFocusView()
    coord.registerDockFocus(dockA)
    coord.registerDockFocus(dockB)
    coord.registerDockFocus(dockB)
    coord.registerDockFocus(dockA)
    coord.unregisterDockFocus(dockA)
    XCTAssertTrue(coord.dockFocusView === dockB, "dockFocus 交差後に新ビュー B が残る")

    let otherA = MessageTextView(metrics: metrics)
    let otherB = MessageTextView(metrics: metrics)
    coord.registerDockOther(otherA)
    coord.registerDockOther(otherB)
    coord.registerDockOther(otherB)
    coord.registerDockOther(otherA)
    coord.unregisterDockOther(otherA)
    XCTAssertTrue(coord.dockOtherTextView === otherB, "dockOther 交差後に新ビュー B が残る")
  }

  private func verifyWindowPriorityActiveFocusPreservationAndDeadPruning() {
    let coord = HarnessFocusCoordinator()
    let window = OrbeWindowFake()
    window.isKey = true
    let root = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
    window.contentView = root
    let metrics = MessageTextView.Metrics(
      font: .systemFont(ofSize: 13), height: 22, lineHeight: 22, leading: 0, trailing: 0)

    let compA = MessageTextView(metrics: metrics)
    let compB = MessageTextView(metrics: metrics)
    root.addSubview(compA)
    coord.registerComposer(compA)
    coord.registerComposer(compB)
    XCTAssertTrue(coord.composerTextView === compA, "ウィンドウ所属済みの A を未所属の B より優先する")

    root.addSubview(compB)
    XCTAssertTrue(coord.composerTextView === compB, "両方ウィンドウ所属時は最新の B を返す")

    XCTAssertTrue(window.makeFirstResponder(compB))
    coord.sync(firstResponder: window.firstResponder)
    XCTAssertEqual(coord.activeFocus, .composer)
    compA.removeFromSuperview()
    XCTAssertNil(compA.window)
    coord.unregisterComposer(compA)
    XCTAssertTrue(coord.composerTextView === compB)
    XCTAssertEqual(coord.activeFocus, .composer, "旧 A の解体解除で新 B の activeFocus を壊さない")

    autoreleasepool {
      let transient = HarnessFocusRegionAnchorView()
      coord.registerRegionAnchor(transient, for: .stream)
      XCTAssertTrue(coord.anchorView(for: .stream) === transient)
    }
    XCTAssertNil(coord.anchorView(for: .stream), "解放済みアンカーの死参照を返さない")
  }

  private func verifyRepresentableUpdateRebindsOnlyOnTargetChange() throws {
    let window = OrbeWindowFake()
    window.isKey = true
    let coord1 = HarnessFocusCoordinator()
    let coord2 = HarnessFocusCoordinator()
    let host = NSHostingView(
      rootView: HarnessFocusRegionAnchor(region: .stream, focusCoordinator: coord1))
    host.frame = NSRect(x: 0, y: 0, width: 120, height: 80)
    window.contentView = host
    flush(window)
    let anchorA = try XCTUnwrap(coord1.anchorView(for: .stream))

    coord1.unregisterRegionAnchor(anchorA, for: .stream)
    XCTAssertNil(coord1.anchorView(for: .stream))
    host.rootView = HarnessFocusRegionAnchor(region: .stream, focusCoordinator: coord1)
    flush(window)
    XCTAssertNil(
      coord1.anchorView(for: .stream),
      "focusCoordinator と region が不変の updateNSView は無条件再登録しない")

    coord1.registerRegionAnchor(anchorA, for: .stream)
    host.rootView = HarnessFocusRegionAnchor(region: .dock, focusCoordinator: coord1)
    flush(window)
    XCTAssertNil(coord1.anchorView(for: .stream), "region 変化で旧 region から解除する")
    XCTAssertTrue(coord1.anchorView(for: .dock) === anchorA, "region 変化で新 region へ登録する")

    host.rootView = HarnessFocusRegionAnchor(region: .dock, focusCoordinator: coord2)
    flush(window)
    XCTAssertNil(coord1.anchorView(for: .dock), "focusCoordinator 変化で旧 coordinator から解除する")
    XCTAssertTrue(
      coord2.anchorView(for: .dock) === anchorA, "focusCoordinator 変化で新 coordinator へ登録する")

    let metrics = MessageTextView.Metrics(
      font: .systemFont(ofSize: 13), height: 22, lineHeight: 22, leading: 0, trailing: 0)
    let makeField:
      (String, HarnessFocusCoordinator, HarnessComposerTextField.FocusSlot) ->
        HarnessComposerTextField = { text, coord, slot in
          HarnessComposerTextField(
            text: text, programmaticSerial: 0, discardUndo: true, placeholder: "",
            isEditable: true, maxLines: 3, metrics: metrics,
            focusCoordinator: coord, focusSlot: slot,
            onWindowAttached: { _ in }, onUserTextChange: { _ in },
            onCompositionChange: { _ in }, onCommit: {}, onKeyCommand: { _ in false })
        }
    let fieldHost = NSHostingView(rootView: makeField("a", coord1, .composer))
    fieldHost.frame = NSRect(x: 0, y: 0, width: 200, height: 40)
    window.contentView = fieldHost
    flush(window)
    let textView = try XCTUnwrap(coord1.composerTextView)

    coord1.unregisterComposer(textView)
    fieldHost.rootView = makeField("b", coord1, .composer)
    flush(window)
    XCTAssertNil(coord1.composerTextView, "focusCoordinator と focusSlot 不変の updateNSView は再登録しない")

    coord1.registerComposer(textView)
    fieldHost.rootView = makeField("b", coord1, .dockOther)
    flush(window)
    XCTAssertNil(coord1.composerTextView, "focusSlot 変化で旧スロットから解除する")
    XCTAssertTrue(coord1.dockOtherTextView === textView, "focusSlot 変化で新スロットへ登録する")

    fieldHost.rootView = makeField("b", coord2, .dockOther)
    flush(window)
    XCTAssertNil(coord1.dockOtherTextView, "focusCoordinator 変化で旧 coordinator から解除する")
    XCTAssertTrue(coord2.dockOtherTextView === textView, "focusCoordinator 変化で新 coordinator へ登録する")
  }

  private func makeSingleOptionAskLine(question: String, header: String) throws -> String {
    try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": question, "header": header,
            "options": [["label": "A", "description": "案A"]], "multiSelect": false,
          ]
        ]
      ])
  }
}
