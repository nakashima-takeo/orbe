import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 整形表示が、文書を信頼しない入力として扱うこと——書かれた HTML の作り直し・外部への接続・画像の範囲。
///
/// 壊れると何が起きるか。人からもらった Markdown を開いただけで、書かれたスクリプトが動く。開いたことや手元のファイルの中身が、
/// 知らないサーバーへ伝わる。作業ツリーの外の画像が、文書の中に出る。
@MainActor
final class RenderedSafetyTests: OrbeTestCase {
  // MARK: - 書かれた HTML

  /// 面に在ってはならないもの（スクリプト・フレーム・埋め込み・CSS・入力部品）の要素。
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

    <video src="a.mp4" onloadstart="\(mark)"></video><audio src="a.mp3" onerror="\(mark)"></audio>

    <form action="a.html"><input name="q" autofocus onfocus="\(mark)">
    <button formaction="a.html">送る</button><textarea>中</textarea></form>

    <svg onload="\(mark)"><script>\(mark)</script><a xlink:href="javascript:\(mark)"><text>図</text></a></svg>

    <noscript><p title="</noscript><img src=1 onerror=\(mark)>"></noscript>

    <template><img src="1" onerror="\(mark)"></template>

    <details open ontoggle="\(mark)" style="color: red" id="body"><summary name="main">折りたたみ</summary>残る中身</details>

    <a href="javascript:\(mark)" target="_blank" ping="a">行き先</a> [行き先](javascript:\(mark))

    <img src="javascript:\(mark)" onerror="\(mark)" alt="絵の代わり">

    <picture><source media="(min-width: 1px)" srcset="wide.png">
    <source media="(prefers-color-scheme: dark)" srcset="a.png 1x, b.png 2x">
    <img src="c.png" background="d.png" alt="明暗"></picture>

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
    let hosted = try hostRendered()
    try hosted.show(try caseFile("a.md", Self.hostile))
    let found = try hosted.view.run(
      Self.leftovers,
      ["elements": Self.forbiddenElements, "attributes": Self.forbiddenAttributes])
    XCTAssertEqual(found as? [String], [])
    XCTAssertEqual(
      try hosted.view.run("return document.documentElement.hasAttribute('data-ran')") as? Bool,
      false, "書かれたスクリプトは動かない")

    let text = try hosted.view.text()
    for kept in ["見出し", "折りたたみ", "残る中身", "行き先", "絵の代わり", "残るセル", "作業", "最後の字"] {
      XCTAssertTrue(text.contains(kept), "「\(kept)」は残る: \(text)")
    }
    let layout = try hosted.view.run(
      """
      const cell = [...document.querySelectorAll("td")].find((td) => td.textContent === "残るセル");
      return [cell.align, cell.closest("table").getAttribute("width")];
      """)
    XCTAssertEqual(layout as? [String], ["center", "240"], "寄せと幅は効く")
  }

  // MARK: - 外部への接続

  /// 作り直しをすり抜けた要素が面に在っても、つなぐ先は `https` の画像だけで、書かれたスクリプトは動かない。
  func testOnlySecureImagesReachAServerEvenIfTheRebuildIsBypassed() throws {
    let hosted = try hostRendered()
    try hosted.show(try caseFile("a.md", "本文\n"))
    let images = try ConnectionCounter()
    let others = try ConnectionCounter()
    let other = "127.0.0.1:\(others.port)"

    try hosted.view.run(
      """
      const html = `
        <img src="http://${other}/a.png">
        <img src="orbe-rendered://rendered/none" onerror="document.documentElement.dataset.ran = 1">
        <script>document.documentElement.dataset.ran = 1</script>
        <script src="https://${other}/a.js"></script>
        <link rel="stylesheet" href="https://${other}/a.css">
        <link rel="preload" as="script" href="https://${other}/b.js">
        <link rel="prefetch" href="https://${other}/c.html">
        <link rel="preconnect" href="https://${other}">
        <style>@import url("https://${other}/b.css");
          @font-face { font-family: far; src: url("https://${other}/a.woff2"); }
          body { font-family: far; }</style>
        <iframe src="https://${other}/a.html"></iframe>
        <object data="https://${other}/a.svg"></object>
        <embed src="https://${other}/b.svg">
        <video src="https://${other}/a.mp4" autoplay></video>
        <audio src="https://${other}/a.mp3" autoplay></audio>
        <svg><use href="https://${other}/c.svg#x"></use></svg>
        <meta http-equiv="refresh" content="0;url=https://${other}/d.html">
        <form action="https://${other}/e.html"></form>
        <a href="https://${other}/f.html" ping="https://${other}/ping">行き先</a>`;
      document.body.append(document.createRange().createContextualFragment(html));
      document.querySelector("form").submit();
      document.querySelector("body > a").click();
      """, ["other": other])

    // 後から置いた画像の接続が届くまで待つ。先に置いた要素の接続は、それより前に届く。
    for round in 1...2 {
      let before = images.connections
      try hosted.view.run(
        "const image = new Image(); image.src = url; document.body.append(image);",
        ["url": "https://127.0.0.1:\(images.port)/\(round).png"])
      pumpMain(until: { images.connections > before }, "https の画像の接続が届く")
    }
    XCTAssertEqual(others.connections, 0)
    XCTAssertEqual(
      try hosted.view.run("return 'ran' in document.documentElement.dataset") as? Bool, false,
      "要素のイベントの処理も script も動かない")
    XCTAssertTrue(try hosted.view.text().contains("本文"), "別のページへ移らない")
  }

  // MARK: - 画像

  /// 出る画像は、実体が文書の属する作業ツリーの中に在るものだけ。ほかは代替テキストになる。
  func testOnlyImagesInsideTheWorktreeAreShown() throws {
    let repo = try TempGitRepo(name: "rendered")
    let picture = try Self.picture()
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
    let markdown = (Array(shown) + Array(hidden)).map { "![\($0.key)](\($0.value))\n" }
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
      return pictures.count + alternatives.count == shown.count + hidden.count
    }
    XCTAssertTrue(settled, "すべての画像が、出るか代替テキストになるかに決まる")
    XCTAssertEqual(Set(pictures), Set(shown.keys))
    XCTAssertEqual(Set(alternatives), Set(hidden.keys))
  }

  private static func picture() throws -> Data {
    let rep = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
        bitsPerPixel: 0))
    return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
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
