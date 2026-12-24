import AppKit
import OrbeEditorCore
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネス Markdown 描画層の共有構文レジストリ・非同期コードハイライトキャッシュ・
/// UTF-8/UTF-16 彩色境界・インラインコード境界 `kern` 幾何・ネイティブ表レイアウトとホバー・
/// コードブロック／本文のヘッドレス UI 契約を守る。
///
/// 壊れると何が起きるか。タブ閉鎖後も Tree-sitter 解析が走り続ける、ストリーミングで確定キャッシュが
/// 汚染される、NFC/NFD や絵文字で彩色範囲がズレる、インラインコードの選択コピーへ不可視文字が混入する、
/// 多列表が縦棒へ潰れるか行ホバーがちらつく、コードコピーが隔離ペーストボードへ届かない。
@MainActor
final class HarnessMarkdownRenderingTests: OrbeTestCase {
  /// テスト実行体の隣（`.build/<config>`）にある本物の Tree-sitter queries バンドル群の根。
  static var buildQueriesRoot: URL {
    Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
  }

  /// `AppSyntaxRegistry.current()` は同一 `BundledResources.root` で単一インスタンスを共用し、
  /// root 変更時は新 root 用のレジストリへ再構築する。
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

  /// `HarnessCodeHighlightStore` は UTF-8 生等価で NFC/NFD を区別して確定キャッシュへ格納し、
  /// 上限超過時は FIFO 追い出しを行い、ストリーミング解析は確定キャッシュを一切汚染しない。
  func testCodeHighlightStoreCachesByRawUTF8EvictsFIFOAndIsolatesStreaming() async {
    let store = makeHighlightStore(limit: 2)
    let nfc = "let \u{304C} = 1"  // が (NFC)
    let nfd = "let \u{304B}\u{3099} = 1"  // か + 濁点 (NFD)
    XCTAssertEqual(nfc, nfd, "前提: Swift の String == は NFC と NFD を等価とみなす")

    let nfcSpans = await store.highlightCommitted(language: "swift", code: nfc)
    let nfdSpans = await store.highlightCommitted(language: "swift", code: nfd)
    XCTAssertFalse(nfcSpans.isEmpty)
    XCTAssertFalse(nfdSpans.isEmpty)
    XCTAssertNotEqual(nfcSpans, nfdSpans, "UTF-16 長の異なる NFC と NFD が別スパンで保持される")
    XCTAssertEqual(store.cachedSpans(language: "swift", code: nfc), nfcSpans)
    XCTAssertEqual(store.cachedSpans(language: "swift", code: nfd), nfdSpans)

    // ストリーミング解析は結果を返しつつ、確定キャッシュへの書き込みも追い出しも起こさない。
    let streamCode = "func streaming() -> Int { return 42 }"
    let streamSpans = await store.highlightStreaming(language: "swift", code: streamCode)
    XCTAssertFalse(streamSpans.isEmpty)
    XCTAssertNil(store.cachedSpans(language: "swift", code: streamCode))
    XCTAssertEqual(store.cachedSpans(language: "swift", code: nfc), nfcSpans)
    XCTAssertEqual(store.cachedSpans(language: "swift", code: nfd), nfdSpans)

    // limit=2 の確定キャッシュへ 3 件目を入れると最古（NFC）のみ FIFO 追い出しされる。
    let thirdCode = "let third = 3"
    let thirdSpans = await store.highlightCommitted(language: "swift", code: thirdCode)
    XCTAssertFalse(thirdSpans.isEmpty)
    XCTAssertNil(store.cachedSpans(language: "swift", code: nfc), "最古キーが FIFO 追い出しされる")
    XCTAssertEqual(store.cachedSpans(language: "swift", code: nfd), nfdSpans)
    XCTAssertEqual(store.cachedSpans(language: "swift", code: thirdCode), thirdSpans)
  }

  /// 事前キャンセル時のキャッシュ非汚染、複数 waiter 合流時の部分キャンセル（キャンセル側のみ即復帰・
  /// 残存 waiter へ正常配信）、および `HarnessStreamModel.cancelBackgroundWork()` による全停止を守る。
  func testCodeHighlightStoreCancellationGuardPartialWaiterAndModelCleanup() async {
    let store = makeHighlightStore(limit: 8)
    // 初回文法ロードを済ませ、直列キュー上の実解析順序を安定させる。
    XCTAssertFalse(store.highlightSync(language: "swift", code: "let warm = 0").isEmpty)

    // 1. 事前キャンセル済みタスクは解析・キャッシュ格納を行わない。
    let guardedCode = "let preCancelled = 1"
    let preCancelled = Task { @MainActor in
      withUnsafeCurrentTask { $0?.cancel() }
      return await store.highlightCommitted(language: "swift", code: guardedCode)
    }
    let preSpans = await preCancelled.value
    XCTAssertTrue(preSpans.isEmpty)
    XCTAssertNil(store.cachedSpans(language: "swift", code: guardedCode))
    // 対照: 通常呼出しではキャッシュされる。
    let normalSpans = await store.highlightCommitted(language: "swift", code: guardedCode)
    XCTAssertFalse(normalSpans.isEmpty)
    XCTAssertNotNil(store.cachedSpans(language: "swift", code: guardedCode))

    // 2. 直列キューを 56KB 解析で塞いでいる間に同一キーへ 2 waiter を合流させ、片方だけキャンセルする。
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

    // 3. HarnessStreamModel.cancelBackgroundWork() が所有ストアの進行中タスクを全停止する。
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

  /// コードブロックの `HighlightTaskKey`・`ResolvedSpans.spansForDisplay` の UTF-8 生比較／生プレフィックス
  /// 維持と、`attributedCode` の UTF-16 サロゲートペア適用を守る。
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

    // UTF-16 サロゲートペア後の実スパン適用。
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

  /// 重複・空・範囲超過の彩色範囲が混ざっても、本文を変えず、正しい範囲だけを彩色する。
  func testAttributedCodeSkipsInvalidHighlightSpans() throws {
    let code = "let 絵 = \"🚀\"\nfunc ok() {}"
    let expectedKeyword = try XCTUnwrap(Theme.Color.syntaxRoleColors[.keyword])
    let hostileSpans = [
      HighlightSpan(range: NSRange(location: 0, length: 3), role: .keyword),
      HighlightSpan(range: NSRange(location: 1, length: 2), role: .string),  // 後退重複
      HighlightSpan(range: NSRange(location: 5, length: 0), role: .comment),  // 空範囲
      HighlightSpan(range: NSRange(location: 0, length: 999), role: .type),  // 範囲超過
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

  /// インラインコードの 6 隣接パターン・改行境界・全角空白・リンク内コードで、不可視文字非混入・
  /// 末尾 1 文字分割・最小視覚隙間・リンク内コードの常時下線付与の不変条件を守る。
  func testInlineCodeSpacingPreservesCopyPurityAndSatisfiesGeometricGaps() throws {
    let font = Theme.Typography.harnessMdBody
    let spaceWidth = HarnessInlineCodeSpacing.characterWidth(" ", font: font)
    let singleGap = HarnessInlineCodeSpacing.singleGap(.standard)
    let doubleGap = HarnessInlineCodeSpacing.doubleGap(.standard)

    // 1. 非空白→コード→非空白（複数文字ランは末尾 1 文字だけへ trailingKern を分割付与）。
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

    // 2. 半角空白→コード→半角空白→非コード: 実測空白幅 + kern が片側必要間隔以上。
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

    // 3. コード→単一空白→コード: 均等配分で合計隙間が両側必要間隔（doubleGap）を満たす。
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

    // 4. コード→コード直接隣接、改行境界、全角空白、リンク内コードの常時下線対象。
    try assertInlineCodeDirectAdjacentNewlineAndLinkEdges(font: font, doubleGap: doubleGap)
  }

  private func assertInlineCodeDirectAdjacentNewlineAndLinkEdges(font: NSFont, doubleGap: CGFloat)
    throws
  {
    let url = try XCTUnwrap(URL(string: "https://example.com"))
    let link = HarnessMarkdownLink.web(url)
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
  /// ストリーミング末尾の単一スロット仮表示は確定キャッシュを汚染せず、UTF-8 生一致／生プレフィックス一致
  /// のみ返す（NFD・別言語・非プレフィックス・空コードは除外）。後続のストリーミング解析で単一スロットを
  /// 上書きし、事前キャンセルでは上書きせず、`cancelAll()` で確実にクリアする。
  func testCodeHighlightStoreStreamingFallbackPrefixUTF8OverwriteAndCancel() async {
    let store = makeHighlightStore(limit: 4)
    let nfc = "let \u{304C} = 1"  // が (NFC)
    let nfd = "let \u{304B}\u{3099} = 1"  // か + 濁点 (NFD)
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

    // 事前キャンセル済みのストリーミング呼び出しは既存スロットを上書きしない。
    let cancelledStream = Task { @MainActor in
      withUnsafeCurrentTask { $0?.cancel() }
      return await store.highlightStreaming(language: "swift", code: "let cancelled = 0")
    }
    let cancelledSpans = await cancelledStream.value
    XCTAssertTrue(cancelledSpans.isEmpty)
    XCTAssertEqual(store.streamingFallbackSpans(language: "swift", code: nfc), firstSpans)

    // 新しいストリーミング解析が完了すると単一スロットが上書きされる。
    let secondCode = "func updated() {}"
    let secondSpans = await store.highlightStreaming(language: "swift", code: secondCode)
    XCTAssertFalse(secondSpans.isEmpty)
    XCTAssertNil(store.streamingFallbackSpans(language: "swift", code: nfc), "旧スロットは置き換わる")
    XCTAssertEqual(
      store.streamingFallbackSpans(language: "swift", code: secondCode + "\n// end"),
      secondSpans)

    // cancelAll() で単一スロットが即座にクリアされる。
    store.cancelAll()
    XCTAssertNil(store.streamingFallbackSpans(language: "swift", code: secondCode))

    // 空コードのストリーミング結果が任意コードへのプレフィックス一致にならない。
    let emptySpans = await store.highlightStreaming(language: "swift", code: "")
    XCTAssertTrue(emptySpans.isEmpty)
    XCTAssertNil(store.streamingFallbackSpans(language: "swift", code: "let any = 1"))
  }
}
