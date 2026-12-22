import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 選択・ホバー・押下保留の維持と解除の契約を守る:
/// 日本語・絵文字本文／コードブロックの同一内容再適用で選択・ホバー・押下保留を維持すること、
/// 押下中の `clearHoveredLink` でクリック保留を捨てないこと、および生成中表示列差し替えの再検証と
/// 表列幅変化・`reloadAll` 非経由のバナー出現／消滅クリア。
extension HarnessLinkHoverTests {
  /// 日本語・絵文字を含むインライン本文およびコードブロックに対して同一内容の `updateNSView`
  /// （キャレット点滅や親再評価相当）を再適用しても内容変更扱いされず、テキスト選択・リンクホバー・
  /// 押下保留が維持される。
  func testSameJapaneseEmojiContentReapplyPreservesSelectionHoverAndPendingPress() throws {
    let controller = HarnessLinkHoverController()
    var opened: [URL] = []
    controller.openURLHandler = { opened.append($0) }

    let markdown = "日本語🚀と [リンク絵文字🔗](https://example.com/jp) の確認"
    let baseRuns: [HarnessMarkdownInlineRun]
    if case .paragraph(let parsed)? = HarnessMarkdown.blocks(markdown).first {
      baseRuns = parsed
    } else {
      return XCTFail("段落が生成されていない")
    }
    // SwiftUI の等価スキップを避けて実 updateNSView を確実に発火させるため、
    // 同じ文字列・同じ属性へ結合される別分割の runs を用意する（点滅・親再評価で updateNSView が走る経路と同等）。
    let reapplyRuns =
      [HarnessMarkdownInlineRun("日"), HarnessMarkdownInlineRun("本語🚀と ")]
      + Array(baseRuns.dropFirst())
    let (window, textView) = try mountInlineRuns(
      runs: baseRuns, width: 420, showsCaret: true, controller: controller)
    defer { window.contentView = nil }

    // 1. テキスト選択＋リンクホバー状態で同一内容の updateNSView を 2 回目適用しても選択・ホバーを維持する。
    XCTAssertTrue(window.makeFirstResponder(textView))
    let selection = NSRange(location: 0, length: 5)  // "日本語🚀"（サロゲートペア境界）
    textView.setSelectedRange(selection)
    XCTAssertEqual(textView.selectedRange(), selection, "前提: サロゲートペア境界の選択が成立する")
    let hitRect = try XCTUnwrap(try firstLinkHitRect(in: textView))
    try sendHover(at: hitRect, in: textView, window: window)
    let hoveredId = try XCTUnwrap(textView.harnessLayoutManager.hoveredLinkId)

    updateMountedInlineRuns(
      reapplyRuns, in: window, width: 420, showsCaret: true, controller: controller)
    XCTAssertEqual(textView.selectedRange(), selection, "日本語・絵文字本文の同一内容再適用で選択を失わない")
    XCTAssertEqual(controller.activeLink?.url.absoluteString, "https://example.com/jp")
    XCTAssertEqual(textView.harnessLayoutManager.hoveredLinkId, hoveredId)

    // 2. リンク押下保留中に同一内容を再適用しても保留が破棄されず、mouseUp で URL が開く。
    let center = textView.convert(NSPoint(x: hitRect.midX, y: hitRect.midY), to: nil)
    textView.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: center, in: window))
    updateMountedInlineRuns(
      baseRuns, in: window, width: 420, showsCaret: true, controller: controller)
    textView.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: center, in: window))
    XCTAssertEqual(opened.map(\.absoluteString), ["https://example.com/jp"])

    // 3. 日本語・絵文字を含むコードブロックも同一内容の再適用でテキスト選択を維持する。
    try assertCodeBlockJapaneseEmojiReapplyPreservesSelection()
  }

  /// ホバー成立後にリンク上で `mouseDown` し、押下中に `host.clearHoveredLink()` でホバーが消えても、
  /// 進行中のクリック保留は破棄されず同じ点での `mouseUp` で URL が開く。
  func testClearHoveredLinkDuringPendingPressPreservesClickOpen() throws {
    let fx = try makeHostedHarnessStreamFixture()
    let (window, host, stream, textView) = (fx.window, fx.host, fx.stream, fx.firstLinkView)
    defer {
      host.teardownLinkHover()
      window.contentView = nil
      stream.cancelBackgroundWork()
    }
    var opened: [URL] = []
    host.linkHoverController.openURLHandler = { opened.append($0) }

    let linkRect = try hitRect(for: "https://example.com/composite", in: textView).rect
    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertEqual(visibleHoverText(host), "https://example.com/composite")

    let center = textView.convert(NSPoint(x: linkRect.midX, y: linkRect.midY), to: nil)
    textView.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: center, in: window))
    host.clearHoveredLink()
    XCTAssertNil(visibleHoverText(host), "前提: 押下中のクリアでホバープレビュー自体は消える")

    textView.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: center, in: window))
    XCTAssertEqual(
      opened.map(\.absoluteString), ["https://example.com/composite"],
      "押下中の clearHoveredLink でクリック保留を捨てず URL を開く")
  }

  /// 生成中の表示列差し替え（`rebuildCommittedForDisplayedSession` / `rebuildPendingForDisplayedSession`）は
  /// 末尾追記等でポインタ下のリンクが同じ位置に留まる間ホバーを維持し、リンク消滅・変化やポインタ外れで即消去する。
  /// また `reloadAll` 非経由の上端バナー出現／消滅でもホバーを即消去する。
  func testLiveProjectionRevalidatesHoverOnAppendAndBannerChangeClears() throws {
    let fx = try makeHostedHarnessStreamFixture()
    let (window, host, stream, textView) = (fx.window, fx.host, fx.stream, fx.firstLinkView)
    defer {
      host.teardownLinkHover()
      window.contentView = nil
      stream.cancelBackgroundWork()
    }

    let baseSource = try XCTUnwrap(stream.previewSource)
    let baseEntries = try XCTUnwrap(baseSource.entriesBySession["s1"])
    let linkRect = try hitRect(for: "https://example.com/composite", in: textView).rect

    // 1. 確定末尾追記・進行中回答追記でホバー中リンクが同じ位置に留まる間はホバーを維持する。
    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertEqual(visibleHoverText(host), "https://example.com/composite")

    let appendedEntries = baseEntries + [.message(text: "後続の確定追記メッセージ")]
    stream.previewSource = makePreviewSource(
      base: baseSource, entriesS1: appendedEntries, pendingS1: [])
    stream.rebuildCommittedForDisplayedSession()
    flush(window)
    XCTAssertEqual(
      visibleHoverText(host), "https://example.com/composite",
      "確定末尾追記でポインタ下のリンク位置が変わらなければホバーを維持する")

    stream.previewSource = makePreviewSource(
      base: baseSource, entriesS1: appendedEntries,
      pendingS1: [.message(text: "進行中ストリーミング追記")])
    XCTAssertTrue(stream.rebuildPendingForDisplayedSession())
    flush(window)
    XCTAssertEqual(
      visibleHoverText(host), "https://example.com/composite",
      "進行中回答追記でもポインタ下のリンクが留まればホバーを維持する")

    // 2. ポインタ外れ時の再検証クリア、およびリンク自体の消滅・バナー出現／消滅による即消去。
    try assertRevalidationClearAndBannerTransitions(
      window: window, host: host, stream: stream, baseSource: baseSource,
      baseEntries: baseEntries, linkRect: linkRect, textView: textView)
  }

  /// 表の先頭行リンクへホバー中、後続行の長いセル追加で列幅が変わりリンクが右へ移動したとき、
  /// 配置確定後の `updateTrackingAreas()` 再検証でプレビューが消去される。
  func testTableColumnWidthShiftClearsHoverOnUpdateTrackingAreas() throws {
    let fx = try makeHostedHarnessStreamFixture()
    let (window, host, stream) = (fx.window, fx.host, fx.stream)
    defer {
      host.teardownLinkHover()
      window.contentView = nil
      stream.cancelBackgroundWork()
    }

    let baseSource = try XCTUnwrap(stream.previewSource)
    let shortTable = """
      | 列1 | 列2 |
      | --- | --- |
      | a | [表リンク](https://example.com/table-shift) |
      | b | 末尾セル |
      """
    stream.previewSource = makePreviewSource(
      base: baseSource, entriesS1: [], pendingS1: [.message(text: shortTable)])
    stream.reloadAll()
    flush(window)

    let linkView = try XCTUnwrap(
      findAll(HarnessInlineLinkTextView.self, in: host).first {
        !allHitRects(for: "https://example.com/table-shift", in: $0).isEmpty
      })
    let initialRevision = linkView.contentRevision
    let initialHit = try hitRect(for: "https://example.com/table-shift", in: linkView)
    let initialMinXInWindow = linkView.convert(initialHit.rect, to: nil).minX
    try sendHover(at: initialHit.rect, in: linkView, window: window)
    XCTAssertEqual(visibleHoverText(host), "https://example.com/table-shift")

    let widenedTable = """
      | 列1 | 列2 |
      | --- | --- |
      | a | [表リンク](https://example.com/table-shift) |
      | b | 末尾セル |
      | 非常に長い列幅拡張セル文字列によって一列目が大きく右へ広がるデータ | c |
      """
    stream.previewSource = makePreviewSource(
      base: baseSource, entriesS1: [], pendingS1: [.message(text: widenedTable)])
    XCTAssertTrue(stream.rebuildPendingForDisplayedSession())
    flush(window)

    let shiftedView = try XCTUnwrap(
      findAll(HarnessInlineLinkTextView.self, in: host).first {
        !allHitRects(for: "https://example.com/table-shift", in: $0).isEmpty
      })
    XCTAssertTrue(shiftedView === linkView, "前提: 同一セルビューが再利用される")
    XCTAssertEqual(
      shiftedView.contentRevision, initialRevision,
      "前提: 先頭行セルは内容・キャレットとも不変のまま再配置される")
    let shiftedHit = try hitRect(for: "https://example.com/table-shift", in: shiftedView)
    let shiftedMinXInWindow = shiftedView.convert(shiftedHit.rect, to: nil).minX
    XCTAssertGreaterThan(
      shiftedMinXInWindow, initialMinXInWindow + 30,
      "前提: 後続行の長いセル追加で先頭行 2 列目のリンクが右へ移動する")

    shiftedView.updateTrackingAreas()
    XCTAssertNil(
      visibleHoverText(host),
      "列幅変化でリンクがポインタ下から右へ移動すると配置確定後の再検証でプレビューが消える")
  }
}

// MARK: - Regression Helpers

extension HarnessLinkHoverTests {
  private func assertCodeBlockJapaneseEmojiReapplyPreservesSelection() throws {
    let code = "let 絵 = \"🚀日本語\"\nlet ok = true"
    let store = HarnessCodeHighlightStore()
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: 360, height: 200),
        styleMask: [.borderless], backing: .buffered, defer: false))
    window.isKey = true
    let makeView = { (width: CGFloat) in
      AnyView(
        HarnessMarkdownCodeBlockView(
          language: "swift", code: code, highlightStore: store,
          isStreamingTail: true, isStaticPreview: true,
          caret: HarnessStreamingCaret(isStatic: true)
        )
        .frame(width: width))
    }
    let hosting = NSHostingView(rootView: makeView(340))
    hosting.frame = NSRect(x: 0, y: 0, width: 380, height: 200)
    window.contentView = hosting
    defer { window.contentView = nil }
    flush(window)

    let codeView = try XCTUnwrap(findFirst(HarnessSelectableTextView.self, in: hosting))
    XCTAssertTrue(window.makeFirstResponder(codeView))
    let selection = NSRange(location: 4, length: 7)  // "絵 = \"🚀"（サロゲートペア境界）
    codeView.setSelectedRange(selection)
    XCTAssertEqual(codeView.selectedRange(), selection, "前提: サロゲートペア境界の選択が成立する")
    // 親幅のみ変えて同一コードの updateNSView を確実に発火させる。
    hosting.rootView = makeView(360)
    flush(window)
    XCTAssertEqual(
      codeView.selectedRange(), selection,
      "日本語・絵文字コードブロックの同一内容再適用で選択を失わない")
  }

  // swiftlint:disable:next function_parameter_count
  private func assertRevalidationClearAndBannerTransitions(
    window: OrbeWindowFake,
    host: HarnessTabHostView,
    stream: HarnessStreamModel,
    baseSource: HarnessStreamModel.PreviewSource,
    baseEntries: [HarnessEntry],
    linkRect: NSRect,
    textView: HarnessInlineLinkTextView
  ) throws {
    // ポインタがリンク外へずれた状態で進行中更新が来ると、配置確定後の再検証で消去する。
    window.pointer = NSPoint(x: 4, y: 4)
    stream.previewSource = makePreviewSource(
      base: baseSource, entriesS1: baseEntries,
      pendingS1: [.message(text: "さらに進行中追記")])
    XCTAssertTrue(stream.rebuildPendingForDisplayedSession())
    flush(window)
    textView.updateTrackingAreas()
    XCTAssertNil(visibleHoverText(host), "再検証時にポインタ下のリンク一致が崩れていれば即消去する")

    // ホバー中リンク自体が消滅する確定差し替えでも即消去する。
    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertEqual(visibleHoverText(host), "https://example.com/composite")
    stream.previewSource = makePreviewSource(
      base: baseSource, entriesS1: [.message(text: "リンクを含まない差し替え本文")], pendingS1: [])
    stream.rebuildCommittedForDisplayedSession()
    flush(window)
    XCTAssertNil(visibleHoverText(host), "ホバー中リンクが消滅する差し替えで即消去する")

    // 元データへ戻し、reloadAll 非経由の上端バナー出現・消滅で即消去されることを直接検証する。
    stream.previewSource = baseSource
    stream.rebuildCommittedForDisplayedSession()
    flush(window)
    let liveView = try XCTUnwrap(
      findAll(HarnessInlineLinkTextView.self, in: host).first {
        !allHitRects(for: "https://example.com/composite", in: $0).isEmpty
      })
    let liveRect = try hitRect(for: "https://example.com/composite", in: liveView).rect

    try sendHover(at: liveRect, in: liveView, window: window)
    XCTAssertNotNil(visibleHoverText(host))
    stream.presentTransientHandoffError("切替に失敗しました")
    XCTAssertNil(visibleHoverText(host), "バナー出現（reloadAll 非経由）で即消去する")

    flush(window)
    let shiftedRect = try hitRect(for: "https://example.com/composite", in: liveView).rect
    try sendHover(at: shiftedRect, in: liveView, window: window)
    XCTAssertNotNil(visibleHoverText(host))
    stream.clearTransientHandoffError()
    XCTAssertNil(visibleHoverText(host), "バナー消滅（reloadAll 非経由）で即消去する")
  }

  private func makePreviewSource(
    base: HarnessStreamModel.PreviewSource,
    entriesS1: [HarnessEntry],
    pendingS1: [HarnessPendingEntry]
  ) -> HarnessStreamModel.PreviewSource {
    HarnessStreamModel.PreviewSource(
      screenMode: base.screenMode,
      cwd: base.cwd,
      sessions: base.sessions,
      entriesBySession: ["s1": entriesS1, "s2": base.entriesBySession["s2"] ?? []],
      pendingBySession: pendingS1.isEmpty ? [:] : ["s1": pendingS1],
      activeGroupsByParent: base.activeGroupsByParent,
      inquiries: base.inquiries,
      waitsBySession: base.waitsBySession,
      isLiveOverride: base.isLiveOverride,
      previewNow: base.previewNow
    )
  }
}
