import AppKit
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// 整形表示が、文書を信頼しない入力として扱うこと——書かれた HTML の作り直し・外部への接続・画像の範囲。
///
/// 壊れると何が起きるか。人からもらった Markdown を開いただけで、書かれたスクリプトが動く。開いたことや手元のファイルの中身が、
/// 知らないサーバーへ伝わる。作業ツリーの外の画像が、文書の中に出る。
@MainActor
final class RenderedSafetyTests: OrbeTestCase {
  // MARK: - 書かれた HTML

  /// 面に在ってはならない要素（スクリプト・フレーム・埋め込み・CSS・入力部品）。
  private static let forbiddenElements = [
    "script", "noscript", "template", "iframe", "frame", "frameset", "object", "embed", "applet",
    "video", "audio", "track", "canvas", "svg", "math", "style", "link", "meta", "base", "form",
    "button", "select", "option", "textarea",
  ]

  /// 面に在ってはならない属性（`on…` のほか）。WebKit が自分で開ける行き先・CSS・ページの名前空間に入るもの。
  private static let forbiddenAttributes = [
    "style", "href", "xlink:href", "id", "name", "srcdoc", "action", "formaction", "background",
    "ping", "target", "data", "poster",
  ]

  /// 動いたら、ページの根に印を付けるスクリプト。
  private static let mark = "document.documentElement.setAttribute('data-ran','1')"

  private static let hostile = """
    # 見出し

    <script>\(mark)</script>

    <style>body { display: none }</style>

    <link rel="stylesheet" href="a.css"><meta http-equiv="refresh" content="0;url=a.html"><base href="b/">

    <iframe srcdoc="<script>\(mark)</script>"></iframe><object data="a.svg"></object><embed src="a.svg">

    <video src="a.mp4" onloadstart="\(mark)">動画の代わり</video><audio src="a.mp3" onerror="\(mark)"></audio>

    <form action="a.html"><input name="q" autofocus onfocus="\(mark)">
    <button formaction="a.html">送る</button><textarea>中</textarea></form>

    <svg onload="\(mark)"><script>\(mark)</script><a xlink:href="javascript:\(mark)"><text>図</text></a></svg>

    <noscript><p title="</noscript><img src=1 onerror=\(mark)>"></noscript>

    <template><img src="1" onerror="\(mark)"></template>

    <details open ontoggle="\(mark)" style="color: red" id="body"><summary name="main">折りたたみ</summary>残る中身</details>

    <a href="a.html" target="_blank" ping="a">行き先</a> [行き先](javascript:\(mark))

    <img src="javascript:\(mark)" onerror="\(mark)" alt="絵の代わり">

    <picture>
    <source media="(min-width: 1px)" srcset="wide.png">
    <source media="(prefers-color-scheme: dark)" srcset="a.png 1x, b.png 2x">
    <img src="c.png" background="d.png" alt="明暗">
    </picture>

    <table width="240"><tr><td align="center" background="a.png">残るセル</td></tr></table>

    - [ ] 作業

    最後の字

    <math><mtext><table><mglyph><style><!--</style><img title="--&gt;&lt;img src=1 onerror=\(mark)&gt;">
    """

  /// 面に在ってはならない要素と属性を挙げる。
  private static let leftovers = """
    const found = [];
    for (const element of document.body.querySelectorAll("*")) {
      const name = element.localName;
      if (elements.includes(name)) found.push(`<${name}>`);
      if (name === "input" && !(element.type === "checkbox" && element.disabled)) {
        found.push("<input>");
      }
      for (const { name: key, value } of element.attributes) {
        const isBad =
          key.startsWith("on") || attributes.includes(key) ||
          (key === "src" && !/^(https|orbe-rendered):/.test(value)) ||
          (key === "srcset" && !/^(https|orbe-rendered):[^\\s,]+$/.test(value)) ||
          (key === "media" && !/^\\(prefers-color-scheme: (dark|light)\\)$/.test(value));
        if (isBad) found.push(`${name}[${key}="${value}"]`);
      }
    }
    return found;
    """

  func testDocumentHTMLLeavesNothingThatRunsLoadsOrNavigates() throws {
    // 読めない画像は代替テキストに替わり、`picture` ごと無くなるので、本物の画像を置く。
    for name in ["a.png", "c.png"] { try pngImage(side: 2).write(to: try caseFile(name, "")) }
    let hosted = try hostRendered()
    hosted.window.appearance = NSAppearance(named: .darkAqua)
    try hosted.show(try caseFile("a.md", Self.hostile))
    try hosted.view.wait(
      until:
        "return document.querySelector('picture > img')?.currentSrc.endsWith('?a.png') ?? false",
      "暗い外観では、明暗で替わる画像の最初の候補が出る")
    let found = try hosted.view.run(
      Self.leftovers,
      ["elements": Self.forbiddenElements, "attributes": Self.forbiddenAttributes])
    XCTAssertEqual(found as? [String], [])
    XCTAssertEqual(
      try hosted.view.run("return document.documentElement.hasAttribute('data-ran')") as? Bool,
      false, "書かれたスクリプトは動かない")

    let text = try hosted.view.text()
    for kept in [
      "見出し", "動画の代わり", "送る", "折りたたみ", "残る中身", "行き先", "絵の代わり", "残るセル", "作業", "最後の字",
    ] {
      XCTAssertTrue(text.contains(kept), "「\(kept)」は残る: \(text)")
    }
    let layout = try hosted.view.run(
      """
      const cell = [...document.querySelectorAll("td")].find((td) => td.textContent === "残るセル");
      return [cell.align, cell.closest("table").getAttribute("width")];
      """)
    XCTAssertEqual(layout as? [String], ["center", "240"], "寄せと幅は効く")
  }

  /// 閉じていないタグや引用符の後ろの本文は消えない。タグの名前を囲みなしで書いた技術文書が、そこで終わって見えないように。
  func testTextAfterAnUnclosedTagStaysVisible() throws {
    let hosted = try hostRendered()
    let openings = [
      "戻り値は List<object> です。", "題は <title> に書く。", "<select>", "<template>", "<details>",
      "<div title='閉じない引用符",
    ]
    for (index, opening) in openings.enumerated() {
      try hosted.show(try caseFile("\(index).md", "\(opening)\n\n# 後ろの見出し\n\n後ろの段落\n"))
      let isVisible = try hosted.view.run(
        """
        return ["後ろの見出し", "後ろの段落"].every((text) =>
          [...document.querySelectorAll("h1, p")].some(
            (element) => element.textContent === text && element.checkVisibility()));
        """)
      let text = try hosted.view.text()
      XCTAssertEqual(isVisible as? Bool, true, "\(opening): \(text)")
    }
  }

  /// コードの囲みを付けずに書いた要素の名前は、閉じタグを持たない要素でも、書かれた字で読める。チェックリストの箱は箱のまま。
  func testTagNamesWrittenAsProseStayReadable() throws {
    let hosted = try hostRendered()
    let prose = "List<object> の <base> に、<input> と <meta> を足す"
    try hosted.show(try caseFile("a.md", "\(prose)\n\n- [ ] 作業 <input type=\"checkbox\">\n"))
    let text = try hosted.view.text()
    XCTAssertTrue(text.contains(prose), text)
    XCTAssertEqual(
      try hosted.view.run("return document.querySelectorAll('input').length") as? Int, 2,
      "チェックリストの箱と、書かれた箱")
  }

  // MARK: - 外部への接続

  /// 作り直しをすり抜けた要素が面に在っても、つなぐ先は `https` の画像だけで、書かれたスクリプトは動かず、別のページへ移らない。
  ///
  /// 守りが 1 つだけ失われても落ちるように、それぞれだけが止めるものを確かめる。読み込みの規則は `preconnect`、CSP は文書の
  /// CSS と `<base>`、スクリプトの停止は `<noscript>` の中身、移動の拒否は殻のページ自身への移動。
  ///
  /// 接続が無いことは、動画と音声の読み込みが終わり、後から置いた画像の接続が 2 回届いた時点で確かめる。先に置いた要素の接続が
  /// それより前に届くことが前提。並べる要素・規則・CSP のどれかを変えたら、種類ごとに、規則と CSP の両方を外すと接続がこの時点
  /// までに届くことと、付けたままでは届かないことを確かめ直す。
  /// 別のページへの移動（`<meta http-equiv="refresh">` とフォームの送信）は、この時点より後に接続するので並べない。
  /// `https` のリンクは押さない。WebKit は押された行き先へ先に接続し、それは規則でも CSP でも止まらない。
  func testOnlySecureImagesReachAServerEvenIfTheRebuildIsBypassed() throws {
    let images = try ConnectionCounter()
    let others = try ConnectionCounter()
    let hosted = try hostRendered()
    try hosted.show(
      try caseFile("a.md", "本文\n\n![図](https://127.0.0.1:\(images.port)/a.png)\n"))
    pumpMain(until: { images.connections > 0 }, "文書に書いた https の画像の接続が届く")

    try hosted.view.run(Self.bypass, ["other": "127.0.0.1:\(others.port)"])
    try hosted.view.wait(
      until: "return [...document.querySelectorAll('video, audio')].every((media) => media.error)",
      "動画と音声の読み込みが終わる")
    for _ in 1...2 { try awaitNewImage(in: hosted) }
    XCTAssertEqual(others.connections, 0)

    let state = try XCTUnwrap(
      try hosted.view.run(
        """
        return {
          ran: "ran" in document.documentElement.dataset,
          isStopped: document.querySelector("noscript > b") !== null,
          base: document.baseURI,
          isStyled: getComputedStyle(document.body).fontFamily === "far",
        };
        """) as? [String: Any])
    XCTAssertEqual(state["ran"] as? Bool, false, "要素のイベントハンドラも script も動かない")
    XCTAssertEqual(state["isStopped"] as? Bool, true, "文書のスクリプトは、CSP とは別に止まっている")
    XCTAssertEqual(
      state["base"] as? String, RenderedPage.url.absoluteString, "相対の行き先の基準は替わらない")
    XCTAssertEqual(state["isStyled"] as? Bool, false, "文書の CSS は効かない")

    // 殻のページへの移動は規則も CSP も通すので、止めるのは移動の拒否だけ。移ると殻が読み直され、本文が消える。
    let web = try XCTUnwrap(hosted.view.responder as? WKWebView)
    web.load(URLRequest(url: RenderedPage.url))
    pumpMain(until: { !web.isLoading }, "移動の要求が終わる")
    XCTAssertTrue(try hosted.view.text().contains("本文"), "別のページへ移らない")
  }

  /// 作り直しを通さずに、外部へつなぐ要素と、書かれたスクリプト・CSS・`<base>` を面に置くスクリプト。
  private static let bypass = """
    const html = `
      <img src="http://${other}/a.png">
      <img src="orbe-rendered://rendered/none" onerror="document.documentElement.dataset.ran = 1">
      <script>document.documentElement.dataset.ran = 1</script>
      <script src="https://${other}/a.js"></script>
      <link rel="stylesheet" href="https://${other}/a.css">
      <link rel="preload" as="script" href="https://${other}/b.js">
      <link rel="preconnect" href="https://${other}">
      <style>@import url("https://${other}/b.css");
        @font-face { font-family: far; src: url("https://${other}/a.woff2"); }
        body { font-family: far; }</style>
      <base href="https://${other}/">
      <noscript><b></b></noscript>
      <iframe src="https://${other}/a.html"></iframe>
      <object data="https://${other}/a.svg"></object>
      <embed src="https://${other}/b.svg">
      <video src="https://${other}/a.mp4" autoplay></video>
      <audio src="https://${other}/a.mp3" autoplay></audio>
      <a href="orbe-rendered://rendered/none" ping="https://${other}/ping">行き先</a>`;
    document.body.append(document.createRange().createContextualFragment(html));
    document.querySelector("body > a").click();
    """

  /// SVG は画像として描くので、中の画像を読み込まない。ページの守りは `https` の画像を通すので、これを止めているのは描き方だけ。
  ///
  /// 接続が無いことは、後から置いた画像の接続が 2 回届いた時点で確かめる。SVG の描き方を変えたら、画像ではなくページに直接置いて描くと
  /// 接続がこの時点までに届くことを、確かめ直す。
  func testAnSvgLoadsNothingItRefersTo() throws {
    let server = try ConnectionCounter()
    let svg = """
      <svg xmlns="http://www.w3.org/2000/svg" width="20" height="20">
      <image href="https://127.0.0.1:\(server.port)/a.png" width="20" height="20"/></svg>
      """
    let hosted = try hostRendered()
    try hosted.show(try caseFile("a.svg", svg))
    for _ in 1...2 { try awaitNewImage(in: hosted) }
    XCTAssertEqual(server.connections, 0)

    try hosted.view.run(
      "document.body.append(document.createRange().createContextualFragment(svg))", ["svg": svg])
    pumpMain(until: { server.connections > 0 }, "対照の確認: ページに直接置いた SVG の画像の接続が届く")
  }

  /// 新しい画像を置き、その接続が届くまで待つ。前の接続の再試行を数えないよう、待ち受けるポートを毎回替える。
  private func awaitNewImage(in hosted: HostedRendered) throws {
    let server = try ConnectionCounter()
    try hosted.view.run(
      "const image = new Image(); image.src = url; document.body.append(image);",
      ["url": "https://127.0.0.1:\(server.port)/a.png"])
    pumpMain(until: { server.connections > 0 }, "後から置いた画像の接続が届く")
  }

  // MARK: - 画像

  /// 出る画像は、実体が文書の属する作業ツリーの中に在るものだけ。ほかは代替テキストになり、代替テキストが無ければファイル名に
  /// なる。`<image>` は、HTML の決まりどおり `<img>` と同じに扱う。
  func testOnlyImagesInsideTheWorktreeAreShown() throws {
    let repo = try TempGitRepo(name: "rendered")
    let picture = try pngImage(side: 2)
    func write(_ data: Data, _ path: String) throws -> URL {
      let url = repo.url(path)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: url)
      return url
    }
    let near = try write(picture, "docs/near.png")
    _ = try write(picture, "img/root.png")
    _ = try write(picture, "docs/text.txt")
    _ = try write(Data("画像ではない".utf8), "docs/broken.png")
    let outside = try caseFile("outside.png", "")
    try picture.write(to: outside)
    for (link, target) in [("in-link.png", near), ("out-link.png", outside)] {
      try FileManager.default.createSymbolicLink(
        at: repo.url("docs/\(link)"), withDestinationURL: target)
    }

    let shown = [
      "同じフォルダ": "near.png", "上のフォルダ": "../img/root.png", "ルートから": "/img/root.png",
      "中を指す symlink": "in-link.png",
    ]
    let hidden = [
      "外": "../../outside.png", "符号化した外": "..%2F..%2Foutside.png",
      "外を指す symlink": "out-link.png", "画像でない種類": "text.txt", "壊れた画像": "broken.png",
      "無いファイル": "none.png", "http": "http://127.0.0.1:9/a.png",
      "data": "data:image/png;base64,\(picture.base64EncodedString())",
      "file": near.absoluteString, "面のスキーム": "orbe-rendered://rendered/image/1?near.png",
    ]
    let unnamed = ["無い図.png": "img/無い図.png", "接続しない図.png": "http://127.0.0.1:9/接続しない図.png?v=1"]
    let markdown =
      (Array(shown) + Array(hidden)).map { "![\($0.key)](\($0.value))\n" }
      + unnamed.values.map { "![](\($0))\n" } + ["<image src=\"near.png\" alt=\"image 要素\">\n"]
    let document = try write(Data(markdown.joined(separator: "\n").utf8), "docs/a.md")

    let hosted = try hostRendered(root: repo.root)
    try hosted.show(document)
    var pictures: [String] = []
    var alternatives: [String] = []
    let settled = try waitUntil(10) {
      let found = try hosted.view.run(
        """
        return [
          [...document.images].filter((image) => image.naturalWidth > 0).map((image) => image.alt),
          [...document.querySelectorAll("p")].map((p) => p.textContent.trim()).filter(Boolean),
        ];
        """)
      let lists = try XCTUnwrap(found as? [[String]])
      (pictures, alternatives) = (lists[0], lists[1])
      return pictures.count + alternatives.count == shown.count + hidden.count + unnamed.count + 1
    }
    XCTAssertTrue(settled, "すべての画像が、出るか代替テキストになるかに決まる")
    XCTAssertEqual(Set(pictures), Set(shown.keys).union(["image 要素"]))
    XCTAssertEqual(Set(alternatives), Set(hidden.keys).union(unnamed.keys))
  }

  /// 代替テキストもファイル名も無い画像は、欠けていることが分かるように行き先を出す（`data:` は種類まで）。行き先の無い `img` は
  /// 何も出さない。
  func testAnImageWithoutAnyNameShowsItsDestination() throws {
    let hosted = try hostRendered()
    try hosted.show(
      try caseFile(
        "a.md",
        """
        ![](http://127.0.0.1:9/)

        ![](data:image/png;base64,iVBORw0KGgo=)

        前<img>後
        """))
    let found = try hosted.view.run(
      """
      return [...document.querySelectorAll("p")].map((p) => {
        const isShown = [...p.children].some((child) => child.getClientRects().length > 0);
        return [p.textContent, isShown ? "枠" : ""];
      });
      """)
    XCTAssertEqual(
      found as? [[String]], [["http://127.0.0.1:9/", "枠"], ["data:image/png", "枠"], ["前後", ""]])
  }
}

/// 127.0.0.1 の空いているポートで待ち、届いた接続を数えてすぐ閉じる。
private final class ConnectionCounter: @unchecked Sendable {
  let port: UInt16
  private let source: any DispatchSourceRead
  private let lock = NSLock()
  private var count = 0

  var connections: Int { lock.withLock { count } }

  init() throws {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let isListening = withUnsafeMutablePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(descriptor, $0, length) == 0 && listen(descriptor, 64) == 0
          && getsockname(descriptor, $0, &length) == 0
      }
    }
    guard isListening else {
      let code = POSIXErrorCode(rawValue: errno) ?? .EIO
      close(descriptor)
      throw POSIXError(code)
    }
    port = UInt16(bigEndian: address.sin_port)
    source = DispatchSource.makeReadSource(
      fileDescriptor: descriptor, queue: DispatchQueue(label: "connection-counter"))
    source.setEventHandler { [weak self] in
      let accepted = accept(descriptor, nil, nil)
      guard accepted >= 0 else { return }
      close(accepted)
      self?.lock.withLock { self?.count += 1 }
    }
    source.setCancelHandler { close(descriptor) }
    source.resume()
  }

  deinit { source.cancel() }
}
