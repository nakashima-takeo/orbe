import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

private struct CopyEndingCase {
  let label: String
  let anchor: String
  let markdown: String
}

extension HarnessSelectionAndCopyTests {
  func testOverhangingResponseCopyButtonCopiesRawMarkdownForAllEndingsAndZoom() throws {
    enableSwiftUIAccessibility()
    let cases = Self.responseCopyCases
    let model = makeResponseCopyStreamModel(cases: cases)

    for percent in [100, 150] {
      let window = mountStreamOffscreen(
        model, zoom: HarnessTextZoom(percent: percent), size: NSSize(width: 720, height: 960))
      defer { window.contentView = nil }

      let buttons = try responseCopyButtonFrames(in: window)
      XCTAssertEqual(buttons.count, cases.count)
      for (item, buttonFrame) in zip(cases, buttons) {
        try assertOverhangingCopy(
          item, buttonFrame: buttonFrame, percent: percent, in: window)
      }
      if percent == 100 {
        try assertCodeBlockCopyDoesNotOverlapResponseCopy(
          responseButtonFrame: buttons[1], in: window)
      }
    }
  }

  func testResponseCopyOverhangDoesNotStealClicksFromFollowingRow() throws {
    enableSwiftUIAccessibility()
    let raw = "直後に右端まで届く作業まとめ行が続く回答です。"
    let longTitle =
      "swift test --filter " + String(repeating: "HarnessSpacingVerification", count: 5)
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/Users/demo",
      sessions: [DesignSceneFixtures.harnessLiveSession("s1", seq: 1, state: .idle)],
      entriesBySession: [
        "s1": [
          .message(text: raw),
          .tool(
            HarnessToolEntry(
              id: "row-after", title: longTitle, kind: "execute",
              status: .completed, content: [], output: "Executed 4 tests")),
        ]
      ])
    let groupId = try XCTUnwrap(model.displayedItems.workGroups.first?.id)

    for percent in [100, 200] {
      if model.isLogExpanded(groupId) { model.toggleLogExpanded(groupId) }
      let window = mountStreamOffscreen(
        model, zoom: HarnessTextZoom(percent: percent), size: NSSize(width: 720, height: 480))
      defer { window.contentView = nil }

      try assertFollowingRowOverlapPriority(
        model: model, groupId: groupId, raw: raw, percent: percent, in: window)
    }
  }

  private func assertFollowingRowOverlapPriority(
    model: HarnessStreamModel, groupId: String, raw: String,
    percent: Int, in window: OrbeWindowFake
  ) throws {
    let answerView = try XCTUnwrap(streamTextViews(in: window).first { $0.string.contains(raw) })
    let insideAnswer = answerView.convert(
      NSPoint(x: answerView.bounds.midX, y: answerView.bounds.midY), to: nil)
    let copyFrame = try XCTUnwrap(try responseCopyButtonFrames(in: window).first)
    let rowButton = try XCTUnwrap(
      try accessibilityNodes(in: window).first {
        $0.role == .button
          && [$0.label, $0.title].compactMap { $0 }.joined(separator: " ")
            .contains("swift test --filter")
      })
    let overlap = copyFrame.intersection(rowButton.frame)
    XCTAssertFalse(overlap.isNull, "\(percent)% コピーボタン下端と直後行上端が重なる")
    XCTAssertGreaterThan(overlap.width, 1, "\(percent)% コピーボタンと直後行が横方向に重なる")
    XCTAssertGreaterThan(overlap.height, 0.5, "\(percent)% コピーボタンと直後行が縦方向に重なる")

    let overlapPoint = window.convertPoint(
      fromScreen: NSPoint(x: overlap.midX, y: overlap.midY))
    let copyOnlyPoint = window.convertPoint(
      fromScreen: NSPoint(x: copyFrame.midX, y: (overlap.maxY + copyFrame.maxY) / 2))

    AppPasteboard.current.clearContents()
    moveStreamPointer(to: insideAnswer, in: window)
    deliverClick(at: overlapPoint, in: window)
    flush(window)
    XCTAssertTrue(
      model.isLogExpanded(groupId), "\(percent)% ホバー中の重なりクリックは前面の直後行を展開する")
    XCTAssertNil(
      AppPasteboard.current.string(forType: .string),
      "\(percent)% ホバー中の重なりクリックで回答コピーが誤発火しない")

    AppPasteboard.current.clearContents()
    moveStreamPointer(to: insideAnswer, in: window)
    moveStreamPointer(to: copyOnlyPoint, in: window)
    deliverClick(at: copyOnlyPoint, in: window)
    flush(window)
    XCTAssertEqual(
      AppPasteboard.current.string(forType: .string), raw,
      "\(percent)% 重ならないコピーボタン側のクリックで原文がコピーされる")
    let copiedTitle = L10n.string(.harnessMarkdownCopied, .ja)
    XCTAssertNotNil(
      findButton(titled: copiedTitle, in: try accessibilityNodes(in: window)),
      "\(percent)% コピー直後はコピー済みボタンが表示されたまま残る")

    AppPasteboard.current.clearContents()
    deliverClick(at: overlapPoint, in: window)
    flush(window)
    XCTAssertFalse(
      model.isLogExpanded(groupId), "\(percent)% コピー直後の重なりクリックでも前面の直後行を折りたためる")
    XCTAssertNil(
      AppPasteboard.current.string(forType: .string),
      "\(percent)% コピー直後の重なりクリックで回答コピーが誤発火しない")
  }

  func testTrailingCommittedResponseCopyButtonIsNotClippedAtMaxZoom() throws {
    enableSwiftUIAccessibility()
    let raw = "ストリーム末尾の確定回答です。\n\n```\nswift test\n```"
    let filler = (0..<6).map { "上のやり取り \($0) です。" }.joined(separator: "\n\n")
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/Users/demo",
      sessions: [DesignSceneFixtures.harnessLiveSession("s1", seq: 1, state: .idle)],
      entriesBySession: [
        "s1": [
          .message(text: filler),
          .message(text: raw),
        ]
      ])
    let window = mountStreamOffscreen(
      model, zoom: HarnessTextZoom(percent: 200), size: NSSize(width: 720, height: 320))
    defer { window.contentView = nil }

    let scrollView = try XCTUnwrap(outerScrollView(in: window))
    model.jumpToBottom(animated: false)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        guard model.sessionStates["s1"]?.scrollRequest == nil,
          model.scrollTracker(for: "s1").scrollLatch?.isConvergingToBottom == false,
          let document = scrollView.documentView,
          (document.bounds.height - scrollView.documentVisibleRect.maxY) <= 1
        else { return false }
        return self.streamTextViews(in: window).contains { $0.string.contains("swift test") }
      },
      timeout: 5.0, "200% で末尾確定回答まで収束する")
    flush(window)

    let buttons = try responseCopyButtonFrames(in: window)
    let trailingButton = try XCTUnwrap(buttons.last)
    let scrollFrame = window.convertToScreen(scrollView.convert(scrollView.bounds, to: nil))
    XCTAssertGreaterThanOrEqual(
      trailingButton.minY, scrollFrame.minY - 0.5,
      "200% でも末尾確定回答のコピーボタン下端が ScrollView でクリップされない")

    try assertOverhangingCopy(
      CopyEndingCase(label: "trailing-200", anchor: "swift test", markdown: raw),
      buttonFrame: trailingButton, percent: 200, in: window)
  }

  private func outerScrollView(in window: NSWindow) -> NSScrollView? {
    var queue = [window.contentView].compactMap { $0 }
    while !queue.isEmpty {
      let view = queue.removeFirst()
      if let scroll = view as? NSScrollView, scroll.enclosingScrollView == nil { return scroll }
      queue.append(contentsOf: view.subviews)
    }
    return nil
  }

  private static let responseCopyCases: [CopyEndingCase] = [
    CopyEndingCase(
      label: "sentence", anchor: "最終行の文章です。",
      markdown: "文で終わる回答です。\n\n最終行の文章です。"),
    CopyEndingCase(
      label: "code", anchor: "swift build",
      markdown: "コードで終わる回答です。\n\n```\nswift build --build-tests\n```"),
    CopyEndingCase(
      label: "table", anchor: "128",
      markdown:
        "表で終わる回答です。\n\n| 項目 | 値 |\n| --- | ---: |\n| テスト | 12 |\n| 実行 | 128 |"),
  ]

  private func makeResponseCopyStreamModel(cases: [CopyEndingCase]) -> HarnessStreamModel {
    HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/Users/demo",
      sessions: [DesignSceneFixtures.harnessLiveSession("s1", seq: 1, state: .idle)],
      entriesBySession: [
        "s1": [
          .message(text: cases[0].markdown),
          .outcome(
            .completed(
              waits: [], reportedTo: nil, held: false,
              meta: HarnessTurnMeta(kind: .claude, model: "claude-opus-4-6", durationMs: 12_000))),
          .message(text: cases[1].markdown),
          .tool(
            HarnessToolEntry(
              id: "c1", title: "swift test", kind: "execute", status: .completed, content: [],
              output: "ok")),
          .message(text: cases[2].markdown),
          .model(
            HarnessModelEntry(
              result: .switched, requested: "claude-opus-4-6", current: "claude-opus-4-6",
              options: [], error: nil)),
        ]
      ])
  }

  private func assertOverhangingCopy(
    _ item: CopyEndingCase, buttonFrame: NSRect, percent: Int, in window: OrbeWindowFake
  ) throws {
    let anchorView = try XCTUnwrap(
      streamTextViews(in: window).first { $0.string.contains(item.anchor) })
    let insidePoint = anchorView.convert(
      NSPoint(x: anchorView.bounds.midX, y: anchorView.bounds.midY), to: nil)
    let overhangClick = window.convertPoint(
      fromScreen: NSPoint(x: buttonFrame.midX, y: buttonFrame.minY + 2))
    XCTAssertLessThan(
      overhangClick.y, blockBottomY(of: anchorView),
      "\(percent)% \(item.label): 回答の下端より外へはみ出した位置を押す")

    AppPasteboard.current.clearContents()
    moveStreamPointer(to: insidePoint, in: window)
    moveStreamPointer(to: overhangClick, in: window)
    deliverClick(at: overhangClick, in: window)
    flush(window)
    XCTAssertEqual(
      AppPasteboard.current.string(forType: .string), item.markdown,
      "\(percent)% \(item.label): はみ出したコピーボタン押下で原文がコピーされる")
  }

  private func assertCodeBlockCopyDoesNotOverlapResponseCopy(
    responseButtonFrame: NSRect, in window: OrbeWindowFake
  ) throws {
    let codeView = try XCTUnwrap(
      streamTextViews(in: window).first { $0.string.contains("swift build") })
    let codeCopyButton = try XCTUnwrap(
      findButton(
        titled: L10n.string(.harnessMarkdownCopy, .ja),
        in: try accessibilityNodes(in: window)))
    XCTAssertFalse(
      responseButtonFrame.intersects(codeCopyButton.frame),
      "100% で 1 行コードのコピーボタンと回答のコピーボタンが重ならない")
    let codeInside = codeView.convert(
      NSPoint(x: codeView.bounds.midX, y: codeView.bounds.midY), to: nil)
    let codeButtonCenter = window.convertPoint(
      fromScreen: NSPoint(x: codeCopyButton.frame.midX, y: codeCopyButton.frame.midY))
    AppPasteboard.current.clearContents()
    moveStreamPointer(to: codeInside, in: window)
    moveStreamPointer(to: codeButtonCenter, in: window)
    deliverClick(at: codeButtonCenter, in: window)
    flush(window)
    XCTAssertEqual(
      AppPasteboard.current.string(forType: .string), "swift build --build-tests",
      "100% でコード自身のコピーボタンも独立して押せる")
  }

  private func mountStreamOffscreen(
    _ model: HarnessStreamModel, zoom: HarnessTextZoom, size: NSSize
  ) -> OrbeWindowFake {
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
        backing: .buffered, defer: false))
    window.contentView = NSHostingView(
      rootView: ObservedSessionStreamHost(model: model)
        .frame(width: size.width, height: size.height)
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver())
        .environment(\.harnessTextZoom, zoom))
    placeOffscreen(window)
    flush(window)
    return window
  }

  private func blockBottomY(of view: HarnessSelectableTextView) -> CGFloat {
    if let scroll = view.enclosingScrollView, scroll.enclosingScrollView != nil {
      return scroll.convert(scroll.bounds, to: nil).minY
    }
    return view.convert(view.logicalBounds, to: nil).minY
  }

  private func responseCopyButtonFrames(in window: NSWindow) throws -> [NSRect] {
    let title = L10n.string(.harnessCopyResponse, .ja)
    return try accessibilityNodes(in: window)
      .filter { $0.role == .button && $0.label == title }
      .map(\.frame)
      .sorted { $0.midY > $1.midY }
  }

  private func streamTextViews(in window: NSWindow) -> [HarnessSelectableTextView] {
    var result: [HarnessSelectableTextView] = []
    var queue = [window.contentView].compactMap { $0 }
    while !queue.isEmpty {
      let view = queue.removeFirst()
      if let matched = view as? HarnessSelectableTextView { result.append(matched) }
      queue.append(contentsOf: view.subviews)
    }
    return result
  }

  private func moveStreamPointer(to windowPoint: NSPoint, in window: OrbeWindowFake) {
    window.pointer = windowPoint
    guard let content = window.contentView,
      let event = NSEvent.mouseEvent(
        with: .mouseMoved, location: windowPoint, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
    else {
      return XCTFail("ポインタイベントを作れない")
    }
    var queue: [NSView] = [content]
    while !queue.isEmpty {
      let view = queue.removeFirst()
      if String(describing: type(of: view)).hasPrefix("NSHostingView<") {
        view.mouseExited(with: event)
        view.mouseEntered(with: event)
        view.mouseMoved(with: event)
      }
      queue.append(contentsOf: view.subviews)
    }
    flush(window)
  }
}
