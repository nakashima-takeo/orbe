import AppKit
import OrbeEditorCore
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class HarnessMarkdownRenderingTests: OrbeTestCase {
  static var buildQueriesRoot: URL {
    Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
  }

  func testAppSyntaxRegistrySharesInstancePerRootAndRebuildsOnRootChange() {
    let previous = BundledResources.root
    defer { BundledResources.root = previous }

    let emptyDir = TestScratch.caseDir.appendingPathComponent("empty-queries", isDirectory: true)
    BundledResources.root = emptyDir
    let first = AppSyntaxRegistry.current()
    let second = AppSyntaxRegistry.current()
    XCTAssertTrue(first === second, "同一 BundledResources.root では単一インスタンスを共用する")
    XCTAssertTrue(first.highlightSync(code: "let x = 1", language: "swift").isEmpty)

    BundledResources.root = Self.buildQueriesRoot
    let rebuilt = AppSyntaxRegistry.current()
    XCTAssertFalse(first === rebuilt, "BundledResources.root が変わるとレジストリを再構築する")
    XCTAssertTrue(rebuilt === AppSyntaxRegistry.current(), "変更後の root でも再構築結果を共用する")
    XCTAssertFalse(
      rebuilt.highlightSync(code: "let x = 1", language: "swift").isEmpty,
      "再構築されたレジストリが新しい root の queries で構文彩色する")
  }

  func testCodeHighlightStoreCachesByRawUTF8EvictsFIFOAndIsolatesStreaming() async {
    let store = makeHighlightStore(limit: 2)
    let nfc = "let \u{304C} = 1"
    let nfd = "let \u{304B}\u{3099} = 1"
    XCTAssertEqual(nfc, nfd, "前提: Swift の String == は NFC と NFD を等価とみなす")

    let nfcSpans = await store.highlightCommitted(language: "swift", code: nfc)
    let nfdSpans = await store.highlightCommitted(language: "swift", code: nfd)
    XCTAssertFalse(nfcSpans.isEmpty)
    XCTAssertFalse(nfdSpans.isEmpty)
    XCTAssertNotEqual(nfcSpans, nfdSpans, "UTF-16 長の異なる NFC と NFD が別スパンで保持される")
    XCTAssertEqual(store.cachedSpans(language: "swift", code: nfc), nfcSpans)
    XCTAssertEqual(store.cachedSpans(language: "swift", code: nfd), nfdSpans)

    let streamCode = "func streaming() -> Int { return 42 }"
    let streamSpans = await store.highlightStreaming(language: "swift", code: streamCode)
    XCTAssertFalse(streamSpans.isEmpty)
    XCTAssertNil(store.cachedSpans(language: "swift", code: streamCode))
    XCTAssertEqual(store.cachedSpans(language: "swift", code: nfc), nfcSpans)
    XCTAssertEqual(store.cachedSpans(language: "swift", code: nfd), nfdSpans)

    let thirdCode = "let third = 3"
    let thirdSpans = await store.highlightCommitted(language: "swift", code: thirdCode)
    XCTAssertFalse(thirdSpans.isEmpty)
    XCTAssertNil(store.cachedSpans(language: "swift", code: nfc), "最古キーが FIFO 追い出しされる")
    XCTAssertEqual(store.cachedSpans(language: "swift", code: nfd), nfdSpans)
    XCTAssertEqual(store.cachedSpans(language: "swift", code: thirdCode), thirdSpans)
  }

  func testCodeHighlightStoreCancellationGuardPartialWaiterAndModelCleanup() async {
    let store = makeHighlightStore(limit: 8)
    XCTAssertFalse(store.highlightSync(language: "swift", code: "let warm = 0").isEmpty)

    let guardedCode = "let preCancelled = 1"
    let preCancelled = Task { @MainActor in
      withUnsafeCurrentTask { $0?.cancel() }
      return await store.highlightCommitted(language: "swift", code: guardedCode)
    }
    let preSpans = await preCancelled.value
    XCTAssertTrue(preSpans.isEmpty)
    XCTAssertNil(store.cachedSpans(language: "swift", code: guardedCode))
    let normalSpans = await store.highlightCommitted(language: "swift", code: guardedCode)
    XCTAssertFalse(normalSpans.isEmpty)
    XCTAssertNotNil(store.cachedSpans(language: "swift", code: guardedCode))

    let heavySwift = String(repeating: "let item = compute(a, b) // c\n", count: 1_900)
    let blocker = Task { @MainActor in
      await store.highlightStreaming(language: "swift", code: heavySwift)
    }
    let sharedCode = "let sharedWaiter = 99"
    let cancelledWaiter = Task { @MainActor in
      await store.highlightCommitted(language: "swift", code: sharedCode)
    }
    let survivingWaiter = Task { @MainActor in
      await store.highlightCommitted(language: "swift", code: sharedCode)
    }
    await Task.yield()
    cancelledWaiter.cancel()
    let cancelledResult = await cancelledWaiter.value
    XCTAssertTrue(cancelledResult.isEmpty, "キャンセルされた waiter だけが空で即復帰する")
    blocker.cancel()
    _ = await blocker.value
    let survivingResult = await survivingWaiter.value
    XCTAssertFalse(survivingResult.isEmpty, "生き残った waiter は共有解析の結果を受け取る")
    XCTAssertEqual(store.cachedSpans(language: "swift", code: sharedCode), survivingResult)

    let previousRoot = BundledResources.root
    defer { BundledResources.root = previousRoot }
    BundledResources.root = Self.buildQueriesRoot
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [], entriesBySession: [:])
    let pendingCommitted = Task { @MainActor in
      await model.codeHighlightStore.highlightCommitted(language: "swift", code: heavySwift)
    }
    let pendingStreaming = Task { @MainActor in
      await model.codeHighlightStore.highlightStreaming(language: "swift", code: heavySwift)
    }
    await Task.yield()
    model.cancelBackgroundWork()
    let stoppedCommitted = await pendingCommitted.value
    let stoppedStreaming = await pendingStreaming.value
    XCTAssertTrue(stoppedCommitted.isEmpty)
    XCTAssertTrue(stoppedStreaming.isEmpty)
    XCTAssertNil(model.codeHighlightStore.cachedSpans(language: "swift", code: heavySwift))
    XCTAssertNil(
      model.codeHighlightStore.streamingFallbackSpans(language: "swift", code: heavySwift))
  }

  func testCodeBlockUTF8EqualityPrefixRetentionAndUTF16SpanApplication() throws {
    let nfc = "let \u{304C} = 1"
    let nfd = "let \u{304B}\u{3099} = 1"
    let keyNFC = HarnessMarkdownCodeBlockView.HighlightTaskKey(
      language: "swift", code: nfc, isStreamingTail: false, isStaticPreview: false)
    let keyNFD = HarnessMarkdownCodeBlockView.HighlightTaskKey(
      language: "swift", code: nfd, isStreamingTail: false, isStaticPreview: false)
    XCTAssertNotEqual(keyNFC, keyNFD, "NFC と NFD で .task(id:) が再実行される別キーになる")
    XCTAssertEqual(Set([keyNFC, keyNFD]).count, 2)

    let dummySpans = [HighlightSpan(range: NSRange(location: 0, length: 3), role: .keyword)]
    let resolved = HarnessMarkdownCodeBlockView.ResolvedSpans(
      language: "swift", code: nfc, spans: dummySpans)
    XCTAssertEqual(resolved.spansForDisplay(language: "swift", code: nfc), dummySpans)
    XCTAssertNil(
      resolved.spansForDisplay(language: "swift", code: nfd),
      "NFD 変化時に古い UTF-16 スパンを再利用しない")
    XCTAssertNil(
      resolved.spansForDisplay(language: "swift", code: nfd + "\nlet b = 2"),
      "NFD 変化時は生プレフィックス不一致で古いスパンを捨てる")
    XCTAssertEqual(
      resolved.spansForDisplay(language: "swift", code: nfc + "\nlet b = 2"),
      dummySpans,
      "追記中および確定遷移中も UTF-8 プレフィックス一致で既彩色スパンを維持する")
    XCTAssertNil(
      resolved.spansForDisplay(language: "swift", code: "let other = 2"),
      "非プレフィックスの別コードでは古いスパンを捨てる")
    let emptyResolved = HarnessMarkdownCodeBlockView.ResolvedSpans(
      language: "swift", code: "", spans: dummySpans)
    XCTAssertNil(
      emptyResolved.spansForDisplay(language: "swift", code: "let x = 1"),
      "空コードの保持結果は任意コードへのプレフィックス一致にしない")

    let code = "let 絵 = \"🚀\"\nfunc ok() {}"
    let registry = LanguageRegistry(queriesRoot: Self.buildQueriesRoot)
    let realSpans = registry.highlightSync(code: code, language: "swift")
    let colored = HarnessMarkdownCodeBlockView.attributedCode(
      code, spans: realSpans, textMetrics: .standard)
    let funcRange = (code as NSString).range(of: "func")
    XCTAssertNotEqual(funcRange.location, NSNotFound)
    let expectedKeyword = try XCTUnwrap(Theme.Color.syntaxRoleColors[.keyword])
    var funcEffective = NSRange()
    XCTAssertEqual(
      colored.attribute(
        .foregroundColor, at: funcRange.location, longestEffectiveRange: &funcEffective,
        in: NSRange(location: 0, length: colored.length)) as? NSColor,
      expectedKeyword)
    XCTAssertEqual(funcEffective, funcRange)
  }

  func testAttributedCodeSkipsInvalidHighlightSpans() throws {
    let code = "let 絵 = \"🚀\"\nfunc ok() {}"
    let expectedKeyword = try XCTUnwrap(Theme.Color.syntaxRoleColors[.keyword])
    let hostileSpans = [
      HighlightSpan(range: NSRange(location: 0, length: 3), role: .keyword),
      HighlightSpan(range: NSRange(location: 1, length: 2), role: .string),
      HighlightSpan(range: NSRange(location: 5, length: 0), role: .comment),
      HighlightSpan(range: NSRange(location: 0, length: 999), role: .type),
    ]
    let safe = HarnessMarkdownCodeBlockView.attributedCode(
      code, spans: hostileSpans, textMetrics: .standard)
    XCTAssertEqual(safe.string, code)
    let letRange = (code as NSString).range(of: "let")
    var letEffective = NSRange()
    XCTAssertEqual(
      safe.attribute(
        .foregroundColor, at: letRange.location, longestEffectiveRange: &letEffective,
        in: NSRange(location: 0, length: safe.length)) as? NSColor,
      expectedKeyword)
    XCTAssertEqual(letEffective, letRange)
  }

  func testInlineCodeSpacingPreservesCopyPurityAndSatisfiesGeometricGaps() throws {
    let font = Theme.Typography.harnessMdBody
    let spaceWidth = HarnessInlineCodeSpacing.characterWidth(" ", font: font)
    let singleGap = HarnessInlineCodeSpacing.singleGap(.standard)
    let doubleGap = HarnessInlineCodeSpacing.doubleGap(.standard)

    let nonSpaceRuns = [
      HarnessMarkdownInlineRun("前文"),
      HarnessMarkdownInlineRun("code", style: .code),
      HarnessMarkdownInlineRun("後文"),
    ]
    let nonSpaceSegs = HarnessInlineCodeSpacing.buildSegments(
      from: nonSpaceRuns, baseFont: font, textMetrics: .standard)
    XCTAssertEqual(nonSpaceSegs.map(\.text).joined(), "前文code後文", "不可視文字を一切挿入しない")
    XCTAssertEqual(nonSpaceSegs.map(\.text), ["前", "文", "cod", "e", "後文"])
    XCTAssertEqual(nonSpaceSegs.map(\.trailingKern), [0, singleGap, 0, singleGap, 0])

    let spacedRuns = [
      HarnessMarkdownInlineRun("a "),
      HarnessMarkdownInlineRun("x", style: .code),
      HarnessMarkdownInlineRun(" b"),
    ]
    let spacedSegs = HarnessInlineCodeSpacing.buildSegments(
      from: spacedRuns, baseFont: font, textMetrics: .standard)
    XCTAssertEqual(spacedSegs.map(\.text).joined(), "a x b")
    let leadingSpaceKern = try XCTUnwrap(spacedSegs.first { $0.text == " " }?.trailingKern)
    let codeTailKern = try XCTUnwrap(spacedSegs.first { $0.text == "x" }?.trailingKern)
    XCTAssertGreaterThanOrEqual(leadingSpaceKern, 0)
    XCTAssertGreaterThanOrEqual(spaceWidth + leadingSpaceKern, singleGap - 0.001)
    XCTAssertGreaterThanOrEqual(spaceWidth + codeTailKern, singleGap - 0.001)

    let twoWithSpace = [
      HarnessMarkdownInlineRun("a", style: .code),
      HarnessMarkdownInlineRun(" "),
      HarnessMarkdownInlineRun("b", style: .code),
    ]
    let twoWithSpaceSegs = HarnessInlineCodeSpacing.buildSegments(
      from: twoWithSpace, baseFont: font, textMetrics: .standard)
    XCTAssertEqual(
      twoWithSpaceSegs[0].trailingKern, twoWithSpaceSegs[1].trailingKern, accuracy: 0.001)
    XCTAssertGreaterThanOrEqual(
      spaceWidth + twoWithSpaceSegs[0].trailingKern + twoWithSpaceSegs[1].trailingKern,
      doubleGap - 0.001)

    try assertInlineCodeDirectAdjacentNewlineAndLinkEdges(font: font, doubleGap: doubleGap)
  }

  private func assertInlineCodeDirectAdjacentNewlineAndLinkEdges(font: NSFont, doubleGap: CGFloat)
    throws
  {
    let url = try XCTUnwrap(URL(string: "https://example.com"))
    let link = HarnessMarkdownLinkSpan(link: .web(url))
    let edgeRuns = [
      HarnessMarkdownInlineRun("c1", style: .code, link: link),
      HarnessMarkdownInlineRun("c2", style: .code, link: link),
      HarnessMarkdownInlineRun("\n"),
      HarnessMarkdownInlineRun("c3", style: .code),
      HarnessMarkdownInlineRun("\u{3000}"),
      HarnessMarkdownInlineRun("link", link: link),
    ]
    let edgeSegs = HarnessInlineCodeSpacing.buildSegments(
      from: edgeRuns, baseFont: font, textMetrics: .standard)
    XCTAssertEqual(edgeSegs.map(\.text).joined(), "c1c2\nc3\u{3000}link")
    let c1Head = try XCTUnwrap(edgeSegs.first { $0.text == "c" })
    let c1Tail = try XCTUnwrap(edgeSegs.first { $0.text == "1" })
    XCTAssertEqual(c1Tail.trailingKern, doubleGap, accuracy: 0.001, "コード直接隣接は doubleGap")
    let c2Seg = try XCTUnwrap(edgeSegs.first { $0.text == "c2" })
    XCTAssertEqual(c2Seg.trailingKern, 0, "改行直前には境界 kern を付けない")
    let newlineSeg = try XCTUnwrap(edgeSegs.first { $0.text == "\n" })
    XCTAssertEqual(newlineSeg.trailingKern, 0, "改行直後には境界 kern を付けない")
    let c3Seg = try XCTUnwrap(edgeSegs.first { $0.text == "c3" })
    XCTAssertGreaterThanOrEqual(c3Seg.trailingKern, 0, "幅十分な全角空白で負 kern にならない")
    XCTAssertNotNil(c1Tail.chipId)
    XCTAssertEqual(c1Head.chipId, c1Tail.chipId, "分割された同一コードランは同じ chipId を持つ")
    XCTAssertNotEqual(c1Tail.chipId, c2Seg.chipId, "隣接コードランは独立 chipId を持つ")
    XCTAssertNotNil(c1Tail.linkId, "リンク内コードランにも下線用 linkId が付く")
    XCTAssertEqual(c1Head.linkId, c1Tail.linkId, "分割された同一リンク内コードランは同じ linkId を持つ")
    XCTAssertNotEqual(c1Tail.linkId, c2Seg.linkId, "隣接リンク内コードランは独立 linkId を持つ")
    XCTAssertEqual(c1Tail.link, .web(url), "リンク内コードでもクリック先 URL は維持する")
    XCTAssertNil(c3Seg.linkId, "リンク外のインラインコードには下線用 linkId を付けない")
    let plainLinkSeg = try XCTUnwrap(edgeSegs.last)
    XCTAssertNotNil(plainLinkSeg.linkId, "通常リンクランには下線用 linkId が付く")
  }

  func makeHighlightStore(limit: Int = HarnessCodeHighlightStore.defaultCacheLimit)
    -> HarnessCodeHighlightStore
  {
    let registry = LanguageRegistry(queriesRoot: Self.buildQueriesRoot)
    return HarnessCodeHighlightStore(limit: limit) { registry }
  }
}

extension HarnessMarkdownRenderingTests {
  func testCodeHighlightStoreStreamingFallbackPrefixUTF8OverwriteAndCancel() async {
    let store = makeHighlightStore(limit: 4)
    let nfc = "let \u{304C} = 1"
    let nfd = "let \u{304B}\u{3099} = 1"
    XCTAssertNil(store.streamingFallbackSpans(language: "swift", code: nfc))

    let firstSpans = await store.highlightStreaming(language: "swift", code: nfc)
    XCTAssertFalse(firstSpans.isEmpty)
    XCTAssertNil(store.cachedSpans(language: "swift", code: nfc), "確定キャッシュへは書き込まない")
    XCTAssertEqual(store.streamingFallbackSpans(language: "swift", code: nfc), firstSpans)
    XCTAssertEqual(
      store.streamingFallbackSpans(language: "swift", code: nfc + "\nlet next = 2"),
      firstSpans,
      "確定遷移で末尾が伸びていても UTF-8 生プレフィックス一致なら仮表示スパンを返す")
    XCTAssertNil(
      store.streamingFallbackSpans(language: "swift", code: nfd),
      "NFD 違いは生 UTF-8 不一致として仮表示を捨てる")
    XCTAssertNil(
      store.streamingFallbackSpans(language: "swift", code: nfd + "\nlet next = 2"),
      "NFD 違いのプレフィックスも仮表示を捨てる")
    XCTAssertNil(store.streamingFallbackSpans(language: "json", code: nfc), "別言語は一致させない")
    XCTAssertNil(
      store.streamingFallbackSpans(language: "swift", code: "let other = 9"),
      "非プレフィックスの別コードは一致させない")

    let cancelledStream = Task { @MainActor in
      withUnsafeCurrentTask { $0?.cancel() }
      return await store.highlightStreaming(language: "swift", code: "let cancelled = 0")
    }
    let cancelledSpans = await cancelledStream.value
    XCTAssertTrue(cancelledSpans.isEmpty)
    XCTAssertEqual(store.streamingFallbackSpans(language: "swift", code: nfc), firstSpans)

    let secondCode = "func updated() {}"
    let secondSpans = await store.highlightStreaming(language: "swift", code: secondCode)
    XCTAssertFalse(secondSpans.isEmpty)
    XCTAssertNil(store.streamingFallbackSpans(language: "swift", code: nfc), "旧スロットは置き換わる")
    XCTAssertEqual(
      store.streamingFallbackSpans(language: "swift", code: secondCode + "\n// end"),
      secondSpans)

    store.cancelAll()
    XCTAssertNil(store.streamingFallbackSpans(language: "swift", code: secondCode))

    let emptySpans = await store.highlightStreaming(language: "swift", code: "")
    XCTAssertTrue(emptySpans.isEmpty)
    XCTAssertNil(store.streamingFallbackSpans(language: "swift", code: "let any = 1"))
  }
}
