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
        <div id='preline' style='white-space:pre-line'>one   two\nthree\r\nfour</div>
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

    // white-space: pre-line: 行内連続空白は折り畳むが、LF / CRLF はグループ境界で跨がない。
    updateQueryAndWait(controller, "one two")
    XCTAssertEqual(controller.totalMatches, 1)
    updateQueryAndWait(controller, "two three")
    XCTAssertEqual(controller.totalMatches, 0, "pre-line の LF を跨いで一致しない")
    updateQueryAndWait(controller, "three four")
    XCTAssertEqual(controller.totalMatches, 0, "pre-line の CRLF を跨いで一致しない")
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
    XCTAssertEqual(controller.totalMatches, 0, "不可視・フォールバック要素は一切ヒットしない")

    updateQueryAndWait(controller, "keepme")
    XCTAssertEqual(
      controller.totalMatches, 4,
      "可視 SVG <text>・閉 <details> の第 1 <summary>・開 <details> の summary/本文のみ一致する")
  }

  /// `stepScript` が 0 件後の遅延描画・`collapsed` Range・親部分木切断で確実に再構築することを守る。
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
      "document.getElementById('root').innerHTML = "
        + "'<p id=\"d1\">alpha</p><div id=\"wrap\"><p>alpha</p></div>';")
    stepAndWait(controller, forward: true)
    XCTAssertEqual(controller.totalMatches, 2, "0 件後の遅延描画を再構築して拾う")
    XCTAssertEqual(controller.displayCurrentNumber, 1)
    XCTAssertTrue(hasHighlights(in: runtime.webView))

    // 2. 直接子削除で live Range が接続維持のまま collapsed になっても再構築して幽霊一致を消す。
    evalVoid(runtime.webView, "document.getElementById('d1').remove();")
    stepAndWait(controller, forward: true)
    XCTAssertEqual(controller.totalMatches, 1, "collapsed Range 検知で再構築される")
    XCTAssertEqual(controller.displayCurrentNumber, 1)

    // 3. 祖先コンテナごと切断され Range が非 collapsed のまま非接続になっても再構築して 0 件へ落とす。
    evalVoid(runtime.webView, "document.getElementById('wrap').remove();")
    stepAndWait(controller, forward: true)
    XCTAssertEqual(controller.totalMatches, 0, "部分木切断検知で再構築される")
    XCTAssertTrue(controller.hasSettledResult)
    XCTAssertFalse(hasHighlights(in: runtime.webView))
  }
}
