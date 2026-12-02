import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// `BrowserFindController` の DOM 照合契約——HTML 空白折畳み（`normal` / `pre` / `pre-line`）、
/// オープン Shadow DOM（インライン host・ネスト `<slot>`・未投影 Light DOM／フォールバック分離）、
/// および不可視・フォールバック要素（SVG `title`/`desc`・閉 `<details>`・`<select>` 等）の除外を守る。
///
/// 壊れると何が起きるか。改行・インデントを含む通常ページで複数語検索が 0 件になる、
/// Shadow host 境界跨ぎで 0 幅 collapsed Range や未投影テキストの幽霊一致が出る、
/// あるいは閉じた `<details>`・SVG `<title>`・`<select>` の不可視テキストが件数へ混入する。
extension BrowserFindControllerTests {
  /// 通常要素の改行・インデント跨ぎ複数語折畳み、`<pre>` 生照合、`pre-line` 改行境界を守る。
  func testFindWhitespaceCollapsingPreAndPreLineBoundaries() throws {
    let html = """
      <!doctype html><html><body>
        <p id='norm'>
          alpha
          <span>   beta</span>
        </p>
        <pre id='code'>foo   bar
      baz</pre>
        <div id='preline' style='white-space:pre-line'>one   two\nthree&#13;\nfour   five&#13;six   seven</div>
        <p id='unicode'>İ😀target</p>
      </body></html>
      """
    let server = try LocalLoopbackHTTPServer(routes: ["/ws": html])
    defer { server.stop() }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    loadAndWait(runtime, url: server.url(for: "/ws"))

    let controller = BrowserFindController()
    controller.open(for: runtime.webView, committedURL: runtime.committedURL)

    // 通常空白: 改行・インデント・インライン要素跨ぎを単一スペースへ折り畳み、正確な Range を組む。
    updateQueryAndWait(controller, "alpha beta")
    XCTAssertEqual(controller.totalMatches, 1)
    let normHighlights = highlightTexts(in: runtime.webView)
    XCTAssertEqual(normHighlights.count, 1)
    let normalized = normHighlights[0].replacingOccurrences(
      of: "\\s+", with: " ", options: .regularExpression)
    XCTAssertEqual(normalized, "alpha beta", "折り畳み空白の開始/終了オフセットがずれず先頭末尾空白を含まない")

    // クエリ側の連続空白も通常要素では折り畳まれて一致する。
    updateQueryAndWait(controller, "alpha   beta")
    XCTAssertEqual(controller.totalMatches, 1)

    // <pre>: 連続空白や改行を折り畳まず生照合する。
    updateQueryAndWait(controller, "foo bar")
    XCTAssertEqual(controller.totalMatches, 0, "<pre> の複数空白は単一スペースクエリへ一致しない")
    updateQueryAndWait(controller, "foo   bar")
    XCTAssertEqual(controller.totalMatches, 1)
    XCTAssertEqual(highlightTexts(in: runtime.webView), ["foo   bar"])
    updateQueryAndWait(controller, "bar baz")
    XCTAssertEqual(controller.totalMatches, 0, "<pre> の改行をスペースへ畳まない")

    assertPreLineOffsetsAndUnicodeExpansion(controller: controller, runtime: runtime)
  }

  private func assertPreLineOffsetsAndUnicodeExpansion(
    controller: BrowserFindController, runtime: BrowserTabRuntime
  ) {
    // white-space: pre-line: DOM に残る CR を前提確認したうえで、LF / CRLF / 単独 CR を跨がない。
    XCTAssertTrue(
      evalBool(
        runtime.webView, "document.getElementById('preline').firstChild.nodeValue.includes('\\r')"),
      "前提: DOM 上の pre-line テキストノードに CR が残存している")
    for (query, expected, reason) in [
      ("one two", 1, "行内連続空白は折り畳む"),
      ("two three", 0, "pre-line の LF を跨いで一致しない"),
      ("three four", 0, "pre-line の CRLF を跨いで一致しない"),
      ("five six", 0, "pre-line の単独 CR を跨いで一致しない"),
    ] {
      updateQueryAndWait(controller, query)
      XCTAssertEqual(controller.totalMatches, expected, "\(query): \(reason)")
    }

    // pre-line 改行後（item.start > 0）の複数語・先頭/末尾空白クエリ・İ(U+0130)+サロゲートペア後続の Range 検証。
    for (query, expectedHighlight, reason) in [
      ("four five", "four   five", "CRLF 後続行（item.start > 0）の複数語 Range がずれない"),
      ("six seven", "six   seven", "単独 CR 後続行（item.start > 0）の複数語 Range がずれない"),
      (" seven", "   seven", "先頭空白クエリで wsStartOff 境界が原テキスト空白開始へ揃う"),
      ("four ", "four   ", "末尾空白クエリで wsEndOff 境界が原テキスト空白終端へ揃う"),
      ("target", "target", "İ(U+0130) 小文字長変化とサロゲートペア直後の Range がずれない"),
      ("😀target", "😀target", "サロゲートペア開始の Range が UTF-16 境界を壊さない"),
    ] {
      updateQueryAndWait(controller, query)
      XCTAssertEqual(controller.totalMatches, 1, "\(query): \(reason)")
      XCTAssertEqual(
        highlightTexts(in: runtime.webView), [expectedHighlight], "\(query): \(reason)")
    }
  }

  /// インライン Shadow host の tree scope 境界分断、ネスト `<slot>` 投影、
  /// 未投影 Light DOM と割当済み `<slot>` フォールバックの非混入を守る。
  func testFindInlineShadowHostNestedSlotsAndFallbackExclusions() throws {
    let html = """
      <!doctype html><html><body>
        <p>pre-txt<span id='ih'>slotted-txt</span>post-txt</p>
        <p>after-inline</p>
        <div id='outer'>
          <span slot='deep'>nested-target</span>
          <span slot='filled'>projected-shown</span>
          <span slot='orphan'>unprojected-secret</span>
        </div>
        <script>
          const ih = document.getElementById('ih').attachShadow({ mode: 'open' });
          ih.innerHTML = '<span>sh-in</span><slot></slot><span>sh-out</span>';
          const outer = document.getElementById('outer').attachShadow({ mode: 'open' });
          outer.innerHTML =
            '<div id="inner"><slot name="deep"></slot></div>'
            + '<slot name="filled">fallback-masked</slot>'
            + '<slot name="empty">fallback-shown</slot>';
          const inner = outer.getElementById('inner').attachShadow({ mode: 'open' });
          inner.innerHTML = '<slot></slot>';
        </script>
      </body></html>
      """
    let server = try LocalLoopbackHTTPServer(routes: ["/shadow": html])
    defer { server.stop() }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    loadAndWait(runtime, url: server.url(for: "/shadow"))

    let controller = BrowserFindController()
    controller.open(for: runtime.webView, committedURL: runtime.committedURL)

    for (query, expected, reason) in [
      ("pre-txt", 1, "インライン host 前方テキストが一致"),
      ("sh-in", 1, "ShadowRoot 内テキストが一致"),
      ("slotted-txt", 1, "<slot> 投影テキストが一致"),
      ("sh-out", 1, "ShadowRoot 後方テキストが一致"),
      ("post-txt", 1, "インライン host 後方テキストが一致"),
      ("after-inline", 1, "後続ブロックが例外中断なく一致"),
      ("pre-txtsh-in", 0, "Light DOM と ShadowRoot の異ツリー境界を跨がない"),
      ("sh-inslotted-txt", 0, "ShadowRoot と投影 Light DOM の異ツリー境界を跨がない"),
      ("slotted-txtsh-out", 0, "投影 Light DOM と ShadowRoot 後続の異ツリー境界を跨がない"),
      ("nested-target", 1, "ネスト <slot> 投影が重複なく 1 件だけ一致"),
      ("projected-shown", 1, "割当済み <slot> の投影 Light DOM が一致"),
      ("unprojected-secret", 0, "未投影 Light DOM が幽霊一致しない"),
      ("fallback-masked", 0, "割当済み <slot> の非表示フォールバックが混入しない"),
      ("fallback-shown", 1, "空 <slot> の可視フォールバックは検索対象になる"),
    ] {
      updateQueryAndWait(controller, query)
      XCTAssertEqual(controller.totalMatches, expected, "\(query): \(reason)")
    }
  }

  /// インライン SVG の `title`/`desc`/`defs`/`metadata`、閉 `<details>` 本文と第 2 `<summary>`、
  /// `<select><option>`、および `<iframe>`/`<canvas>`/`<audio>`/`<video>`/`<object>`/`<template>` を除外する。
  func testFindExcludesSVGMetadataClosedDetailsSelectAndFallbackElements() throws {
    let html = """
      <!doctype html><html><body>
        <svg width='40' height='20'>
          <title>skipme</title>
          <desc>skipme</desc>
          <defs><text>skipme</text></defs>
          <metadata>skipme</metadata>
          <text x='0' y='15'>keepme svg-text</text>
        </svg>
        <details>
          <summary>keepme closed-summary</summary>
          <p>skipme closed-body</p>
          <summary>skipme second-summary</summary>
        </details>
        <details open>
          <summary>keepme open-summary</summary>
          <p>keepme open-body</p>
        </details>
        <select><option>skipme option</option></select>
        <iframe>skipme iframe</iframe>
        <canvas>skipme canvas</canvas>
        <audio>skipme audio</audio>
        <video>skipme video</video>
        <object>skipme object</object>
        <template><p>skipme template</p></template>
        <div style='content-visibility:hidden'><p style='visibility:visible'>skipme cv-hidden</p></div>
        <div style='content-visibility:auto'>keepme cv-auto</div>
        <span style='display:inline;content-visibility:hidden'>keepme cv-inline</span>
        <ruby style='content-visibility:hidden'>
          keepme cv-ruby<rt style='content-visibility:hidden'>keepme cv-rt</rt>
        </ruby>
        <svg width='40' height='20' style='content-visibility:hidden'>
          <text x='0' y='15'>skipme cv-outer-svg</text>
        </svg>
        <svg width='40' height='20'>
          <svg style='content-visibility:hidden'><text x='0' y='15'>keepme cv-nested-svg</text></svg>
        </svg>
        <div style='visibility:hidden'>skipme vis-parent<span style='visibility:visible'>keepme vis-child</span></div>
      </body></html>
      """
    let server = try LocalLoopbackHTTPServer(routes: ["/exclude": html])
    defer { server.stop() }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    loadAndWait(runtime, url: server.url(for: "/exclude"))

    let controller = BrowserFindController()
    controller.open(for: runtime.webView, committedURL: runtime.committedURL)

    updateQueryAndWait(controller, "skipme")
    XCTAssertEqual(controller.totalMatches, 0, "不可視・content-visibility:hidden・フォールバック要素は一致しない")

    updateQueryAndWait(controller, "keepme")
    XCTAssertEqual(
      controller.totalMatches, 10,
      "可視 SVG・details・content-visibility:auto/非適用 inline/ruby/nested-svg・visibility 再可視化子孫のみ一致する")
  }

  /// `<slot>` の逆順投影・`slotAssignment: "manual"` 逆順・異／同 `<slot>` 非連続割当で
  /// グループを分断し、`collapsed` Range 混入や別スロット誤ハイライトを防ぐことを守る。
  func testFindSlotReverseOrderManualAssignmentAndNonContiguousBoundaries() throws {
    let html = """
      <!doctype html><html><body>
        <div id='rev'><span slot='first'>alpha</span><span slot='second'>beta</span></div>
        <div id='rev-step'><span slot='first'>step-b</span><span slot='second'>step-a</span></div>
        <p>step-astep-b</p><p>step-astep-b</p>
        <div id='manual'><span id='m1'>m-first</span><span id='m2'>m-second</span></div>
        <div id='split'>
          <span slot='a'>left</span><span>unprojected-mid</span><span slot='b'>right</span>
          <span slot='s1'>part1</span><span slot='other'>other-vis</span><span slot='s1'>part2</span>
          <span slot='s2'>join</span><span slot='s2'>ed</span>
        </div>
        <script>
          const rev = document.getElementById('rev').attachShadow({ mode: 'open' });
          rev.innerHTML = '<slot name="second"></slot><slot name="first"></slot>';
          const revStep = document.getElementById('rev-step').attachShadow({ mode: 'open' });
          revStep.innerHTML = '<slot name="second"></slot><slot name="first"></slot>';
          const man = document.getElementById('manual').attachShadow({
            mode: 'open', slotAssignment: 'manual'
          });
          man.innerHTML = '<slot id="ms"></slot>';
          man.getElementById('ms').assign(
            document.getElementById('m2'), document.getElementById('m1'));
          const sp = document.getElementById('split').attachShadow({ mode: 'open' });
          sp.innerHTML =
            '<slot name="a"></slot><slot name="b"></slot>'
            + '<slot name="s1"></slot><slot name="other"></slot><slot name="s2"></slot>';
        </script>
      </body></html>
      """
    let server = try LocalLoopbackHTTPServer(routes: ["/slots": html])
    defer { server.stop() }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    loadAndWait(runtime, url: server.url(for: "/slots"))

    let controller = BrowserFindController()
    controller.open(for: runtime.webView, committedURL: runtime.committedURL)

    for (query, expected, reason) in [
      ("betaalpha", 0, "名前付き <slot> 逆順投影境界で collapsed Range を作らない"),
      ("m-secondm-first", 0, "slotAssignment: manual 逆順割当で collapsed Range を作らない"),
      ("m-second", 1, "manual 逆順の先頭投影は一致する"),
      ("m-first", 1, "manual 逆順の後続投影は一致する"),
      ("leftright", 0, "別 <slot> 間の未投影 Light DOM 越しに連結しない"),
      ("part1part2", 0, "同一 <slot> 内の非連続割当で間にある別スロットを包含しない"),
      ("part1", 1, "非連続割当の前要素自体は一致する"),
      ("part2", 1, "非連続割当の後要素自体は一致する"),
      ("other-vis", 1, "間に挟まった別スロット要素自体は一致する"),
      ("joined", 1, "同一 <slot> 内の連続割当は通常どおり連結一致する"),
    ] {
      updateQueryAndWait(controller, query)
      XCTAssertEqual(controller.totalMatches, expected, "\(query): \(reason)")
    }

    // 逆順投影境界と同じ語が後続通常 DOM にあるとき、collapsed Range を混入させず stepAndWait で進行できる。
    updateQueryAndWait(controller, "step-astep-b")
    XCTAssertEqual(controller.totalMatches, 2, "逆順投影の collapsed Range が先頭一致として混入しない")
    XCTAssertEqual(controller.displayCurrentNumber, 1)
    stepAndWait(controller, forward: true)
    XCTAssertEqual(controller.displayCurrentNumber, 2, "collapsed による 1 巻き戻しなく 2 件目へ進む")
    stepAndWait(controller, forward: true)
    XCTAssertEqual(controller.displayCurrentNumber, 1, "末尾から先頭へ循環する")
  }

  /// `stepScript` が 0 件後の遅延描画・`collapsed` Range・Shadow Host 切断による
  /// 非 `collapsed` かつ `!isConnected` な Range で確実に再構築することを守る。
  func testFindStepRebuildsAfterDelayedRenderCollapsedAndDisconnectedSubtree() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/dyn": "<!doctype html><html><body><div id='root'></div></body></html>"
    ])
    defer { server.stop() }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    loadAndWait(runtime, url: server.url(for: "/dyn"))

    let controller = BrowserFindController()
    controller.open(for: runtime.webView, committedURL: runtime.committedURL)
    updateQueryAndWait(controller, "alpha")
    XCTAssertEqual(controller.totalMatches, 0)
    XCTAssertTrue(controller.hasSettledResult)

    // 1. 0 件後に要素が遅延描画されたら Enter（findNext）で再構築して一致を拾う。
    evalVoid(
      runtime.webView,
      """
      const root = document.getElementById('root');
      root.innerHTML = '<p id="d1">alpha</p><div id="sh-host"></div>';
      const sr = document.getElementById('sh-host').attachShadow({ mode: 'open' });
      sr.innerHTML = '<p>alpha</p>';
      """)
    stepAndWait(controller, forward: true)
    XCTAssertEqual(controller.totalMatches, 2, "0 件後の遅延描画を再構築して拾う")
    XCTAssertEqual(controller.displayCurrentNumber, 1)
    XCTAssertTrue(hasHighlights(in: runtime.webView))

    // 2. 直接子削除で live Range が接続維持のまま collapsed になっても再構築して幽霊一致を消す。
    evalVoid(runtime.webView, "document.getElementById('d1').remove();")
    stepAndWait(controller, forward: true)
    XCTAssertEqual(controller.totalMatches, 1, "collapsed Range 検知で再構築される")
    XCTAssertEqual(controller.displayCurrentNumber, 1)

    // 3. Shadow Host 切断で Range が非 collapsed かつ !isConnected になっても再構築して 0 件へ落とす。
    evalVoid(runtime.webView, "document.getElementById('sh-host').remove();")
    XCTAssertTrue(
      evalBoolInFindWorld(
        runtime.webView,
        """
        const bag = globalThis[Symbol.for("orbe.browser.find")];
        const st = bag && bag.find;
        if (!st || st.ranges.length !== 1) return false;
        const r = st.ranges[0];
        return !r.startContainer.isConnected && !r.endContainer.isConnected && !r.collapsed;
        """),
      "前提: Shadow Host 削除直後は非 collapsed かつ !isConnected な Range が残っている")
    stepAndWait(controller, forward: true)
    XCTAssertEqual(controller.totalMatches, 0, "!isConnected 検知で再構築される")
    XCTAssertTrue(controller.hasSettledResult)
    XCTAssertFalse(hasHighlights(in: runtime.webView))
  }
}
