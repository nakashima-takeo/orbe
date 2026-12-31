import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessInquiryDockTests {
  func testPermissionDockPrefixesOnlyCommandWithDollar() throws {
    enableSwiftUIAccessibility()
    let command = "swift test --filter A"
    let withCommand = HarnessPermissionMaterials(
      kind: "execute", content: [.text("テストを実行する")],
      rawInput: .object(["command": .string(command)]))
    let window = mountPreviewDockWindow(inquiries: [
      permissionInquiry(id: "p-command", title: command, kind: "execute", materials: withCommand)
    ])
    defer { window.contentView = nil }
    let texts = try accessibilityStaticTexts(in: window)
    XCTAssertEqual(texts.filter { $0 == "$" }.count, 1)
    XCTAssertEqual(texts.filter { $0 == command }.count, 1, "題名がコマンドと同じなら題名を省く")
    XCTAssertTrue(texts.contains("テストを実行する"))
    XCTAssertFalse(
      texts.contains(try XCTUnwrap(withCommand.arguments?.text)), "引数は初めは畳んでいる")

    let noteOnly = mountPreviewDockWindow(inquiries: [
      permissionInquiry(
        id: "p-note", title: "Bash", kind: "execute",
        materials: HarnessPermissionMaterials(kind: "execute", content: [.text("テストを実行する")]))
    ])
    defer { noteOnly.contentView = nil }
    XCTAssertFalse(try accessibilityStaticTexts(in: noteOnly).contains("$"), "説明には $ を付けない")
  }

  func testPermissionActionsLayoutSingleRowWideAndTwoRowsNarrowWithoutOverlap() throws {
    enableSwiftUIAccessibility()
    let allowOnce = "今回のみ許可"
    let allowLong = "常にこの長いカスタムツール実行を自動承認する選択肢ラベル検証用"
    let reject = "拒否"
    let elevateLabel = L10n.string(.harnessInquiryElevateToNever, .ja)
    let inquiry = HarnessInquiry(
      id: "p-layout", sessionId: "s1",
      kind: .permission(
        HarnessPermissionInquiry(
          toolCallId: "tc-layout", title: "echo hi", kind: "execute",
          options: [
            HarnessACPPermissionOption(optionId: "o1", name: allowOnce, kind: .allowOnce),
            HarnessACPPermissionOption(optionId: "o2", name: allowLong, kind: .allowAlways),
            HarnessACPPermissionOption(optionId: "o3", name: reject, kind: .rejectOnce),
          ],
          materials: HarnessPermissionMaterials(kind: "execute", content: [.text("echo hi")]))))
    let titles = [allowOnce, allowLong, reject]

    try verifyWidePermissionActionsSingleRow(
      inquiry: inquiry, optionTitles: titles, elevateTitle: elevateLabel)

    try verifyNarrowPermissionActionsTwoRowsAndClamped(
      inquiry: inquiry, optionTitles: titles, elevateTitle: elevateLabel, width: 240)

    try verifyNarrowPermissionActionsTwoRowsAndClamped(
      inquiry: inquiry, optionTitles: titles, elevateTitle: elevateLabel, width: 200)
  }

  func testQuestionOtherTextCommitRespects350msGuardInquiryIdAndSubmitsAfterInterval() throws {
    let env = try makeLiveStream(launcher: nil)
    let (hub, body, stream) = (env.hub, env.body, env.stream)
    defer {
      body.detachForClose()
      Support.shutdown(hub)
    }
    let dock = stream.inquiryDock
    var clock: TimeInterval = 14_000
    dock.confirmGuard.monotonicNow = { clock }

    let askLine = try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": "1 問目", "header": "問1", "multiSelect": false,
            "options": [["label": "A", "description": ""]],
          ],
          [
            "question": "2 問目", "header": "問2", "multiSelect": false,
            "options": [["label": "B", "description": ""]],
          ],
        ]
      ])
    hub.submitHuman(askLine)
    pumpMain(until: { dock.activeInquiry != nil }, timeout: Support.timeout)
    let inquiryId = try XCTUnwrap(dock.activeInquiryId)

    dock.selectSingleOption(at: 1, focusOtherIfSelected: false)
    dock.updateOtherText("first-other", inquiryId: inquiryId, questionIndex: 0)
    clock += 0.34
    dock.handleOtherTextCommit(inquiryId: inquiryId)
    XCTAssertEqual(
      dock.questionDraft(for: inquiryId, count: 2).currentQuestionIndex, 0,
      "出現直後 350ms 未満は handleOtherTextCommit で次問遷移しない")

    clock += 0.01
    dock.handleOtherTextCommit(inquiryId: "stale-id")
    XCTAssertEqual(
      dock.questionDraft(for: inquiryId, count: 2).currentQuestionIndex, 0,
      "inquiryId 不一致では handleOtherTextCommit を抑止する")
    dock.handleOtherTextCommit(inquiryId: inquiryId)
    XCTAssertEqual(
      dock.questionDraft(for: inquiryId, count: 2).currentQuestionIndex, 1,
      "350ms 経過＋ID 一致の handleOtherTextCommit で次問へ進む")

    dock.selectSingleOption(at: 1, focusOtherIfSelected: false)
    dock.updateOtherText("second-other", inquiryId: inquiryId, questionIndex: 1)
    clock += 0.10
    dock.handleOtherTextCommit(inquiryId: inquiryId)
    XCTAssertEqual(hub.inquiries.count, 1, "次問遷移直後 350ms 未満は最終送信を抑止する")

    clock += 0.30
    dock.handleOtherTextCommit(inquiryId: "stale-id")
    XCTAssertEqual(hub.inquiries.count, 1, "最終問でも inquiryId 不一致は送信を抑止する")

    dock.handleOtherTextCommit(inquiryId: inquiryId)
    XCTAssertTrue(hub.inquiries.isEmpty, "350ms 経過＋ID 一致で実ハブへ回答が受理される")
    XCTAssertTrue(
      hub.entries(forSession: "s1").contains(
        .userAnswered(question: inquiryId, answers: ["first-other", "second-other"])))
    Support.waitForOutcomes(in: hub, atLeast: 1)
  }

  private func verifyWidePermissionActionsSingleRow(
    inquiry: HarnessInquiry,
    optionTitles: [String],
    elevateTitle: String
  ) throws {
    let window = mountPreviewDockWindow(inquiries: [inquiry], width: 700)
    defer { window.contentView = nil }
    let nodes = try accessibilityNodes(in: window)
    let optionFrames = try optionTitles.map { title in
      try XCTUnwrap(findButton(titled: title, in: nodes), "広幅で選択肢 '\(title)' が見つかる").frame
    }
    let elevateFrame = try XCTUnwrap(
      findButton(titled: elevateTitle, in: nodes), "広幅で自動許可リンクが見つかる"
    ).frame

    assertNoOverlapAndWithinWindow(optionFrames + [elevateFrame], in: window, context: "広幅 700pt")
    for frame in optionFrames {
      XCTAssertEqual(
        frame.midY, elevateFrame.midY, accuracy: 2.0,
        "広幅では選択肢ボタンと自動許可リンクが同一行に並ぶ")
      XCTAssertLessThanOrEqual(
        frame.maxX, elevateFrame.minX + 0.5,
        "広幅では選択肢ボタン群の右に自動許可リンクが配置される")
    }
  }

  private func verifyNarrowPermissionActionsTwoRowsAndClamped(
    inquiry: HarnessInquiry,
    optionTitles: [String],
    elevateTitle: String,
    width: CGFloat
  ) throws {
    let window = mountPreviewDockWindow(inquiries: [inquiry], width: width)
    defer { window.contentView = nil }
    let nodes = try accessibilityNodes(in: window)
    let optionFrames = try optionTitles.map { title in
      try XCTUnwrap(
        findButton(titled: title, in: nodes), "狭幅 \(Int(width))pt で選択肢 '\(title)' が見つかる"
      ).frame
    }
    let elevateFrame = try XCTUnwrap(
      findButton(titled: elevateTitle, in: nodes), "狭幅 \(Int(width))pt で自動許可リンクが見つかる"
    ).frame

    assertNoOverlapAndWithinWindow(
      optionFrames + [elevateFrame], in: window, context: "狭幅 \(Int(width))pt")
    let lowestOptionMinY = try XCTUnwrap(optionFrames.map(\.minY).min())
    XCTAssertLessThanOrEqual(
      elevateFrame.maxY, lowestOptionMinY + 0.5,
      "狭幅 \(Int(width))pt では ViewThatFits により自動許可リンクが全選択肢ボタンの下段へ折り返される")
  }

  private func assertNoOverlapAndWithinWindow(
    _ frames: [NSRect],
    in window: NSWindow,
    context: String
  ) {
    let windowBounds = window.frame
    for (idx, frame) in frames.enumerated() {
      XCTAssertGreaterThan(frame.width, 0, "\(context): ボタン \(idx) の幅が正")
      XCTAssertGreaterThan(frame.height, 0, "\(context): ボタン \(idx) の高さが正")
      XCTAssertGreaterThanOrEqual(
        frame.minX, windowBounds.minX - 0.5, "\(context): ボタン \(idx) が左端をはみ出さない")
      XCTAssertLessThanOrEqual(
        frame.maxX, windowBounds.maxX + 0.5, "\(context): ボタン \(idx) が右端をはみ出さない")
      XCTAssertLessThanOrEqual(
        frame.width, windowBounds.width + 0.5, "\(context): ボタン \(idx) の幅がカード幅を超えない")
    }
    for i in frames.indices {
      for j in (i + 1)..<frames.count {
        let overlap = frames[i].intersection(frames[j])
        let area = overlap.isNull ? 0 : max(0, overlap.width) * max(0, overlap.height)
        XCTAssertEqual(area, 0, accuracy: 0.5, "\(context): ボタン \(i) と \(j) が物理的に重ならない")
      }
    }
  }
}
