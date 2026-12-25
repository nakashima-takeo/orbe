import AppKit
import OrbeEditorCore
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 整形表示を、本物の殻のページと WebKit の面で動かすテストの足場。中身は WebKit が作った DOM から読む。
@MainActor
struct HostedRendered {
  let view: RenderedView
  let tab: WorkspaceTab
  let window: OrbeWindowFake
  var pane: EditorPaneView { tab.group.view.editor }
  var session: EditorSession { tab.group.editor }

  /// 人が開いたときと同じように `url` を開き、整形表示の中身が見えるまで待つ。
  @discardableResult
  func show(_ url: URL, file: StaticString = #filePath, line: UInt = #line) throws
    -> EditorDocument
  {
    let document = try session.open(url, as: .pinned, countsAsOpened: true)
    waitShown(file: file, line: line)
    return document
  }

  /// 今の文書の整形表示の中身が見えるまで待つ。
  func waitShown(file: StaticString = #filePath, line: UInt = #line) {
    view.waitShown(in: pane, file: file, line: line)
  }

  /// 今の文書の見せ方を、上のバーのボタンと同じ経路で替え、見えるまで待つ。
  func setForm(_ form: DocumentForm, file: StaticString = #filePath, line: UInt = #line) {
    pane.shell.performFileAction(.show(form))
    pane.layoutSubtreeIfNeeded()
    if form == .rendered { waitShown(file: file, line: line) }
  }

  /// 整形表示の面を、字 `word` が上端に来るまでスクロールし、読んでいる所が届くまで待つ。
  func scroll(to word: String, file: StaticString = #filePath, line: UInt = #line) throws {
    let stack = session.documentStack(of: try XCTUnwrap(session.activeDocument))
    let before = stack.place
    let top = try XCTUnwrap(try view.top(of: word), "\(word) が面に在る", file: file, line: line)
    try view.run("document.scrollingElement.scrollTop += top", ["top": top])
    pumpMain(until: { stack.place != before }, "読んでいる所が届く", file: file, line: line)
  }

  /// 字 `text` のリンクを押す。
  func press(link text: String, file: StaticString = #filePath, line: UInt = #line) throws {
    let pressed = try view.run(
      """
      const link = [...document.querySelectorAll("a")].find((a) => a.textContent === text);
      link?.click();
      return Boolean(link);
      """, ["text": text])
    XCTAssertEqual(pressed as? Bool, true, "リンク「\(text)」が面に在る", file: file, line: line)
  }

  /// 新しい `https` の画像を置いて、その接続が届き、読めずに終わるまで待つ操作を、2 回繰り返す。戻った時点で、呼ぶ前に面に置かれた
  /// 画像の接続は、つなぎ直しも含めて届いている。前の接続の再試行を数えないよう、待ち受けるポートを毎回替える。
  func awaitLaterImages() throws {
    for _ in 1...2 {
      let server = try ConnectionCounter()
      try view.run(
        """
        const image = new Image();
        const ended = new Promise((resolve) => image.addEventListener("error", resolve));
        image.src = url;
        document.body.append(image);
        await ended;
        """, ["url": "https://127.0.0.1:\(server.port)/a.png"])
      pumpMain(until: { server.connections > 0 }, "後から置いた画像の接続が届く")
    }
  }
}

extension RenderedView {
  /// `pane` の整形表示の中身が見えるまで待つ。WebKit の子プロセスの起動を含みうるので、上限を長く取る。
  func waitShown(
    in pane: EditorPaneView, file: StaticString = #filePath, line: UInt = #line
  ) {
    pane.layoutSubtreeIfNeeded()
    pumpMain(
      until: { pane.rendered?.isShown == true && self.responder.alphaValue == 1 }, timeout: 30,
      "整形表示の中身が見える", file: file, line: line)
  }

  /// 面の文書でスクリプトを実行し、返した値を受け取る。Orbe のスクリプト（`OrbeView` など）は、`world` が
  /// `RenderedPage.world` のときだけ見える。
  @discardableResult
  func run(
    _ script: String, _ arguments: [String: Any] = [:], in world: WKContentWorld = .defaultClient
  ) throws -> Any? {
    let web = try XCTUnwrap(responder as? WKWebView)
    var result: Result<Any, any Error>?
    web.callAsyncJavaScript(script, arguments: arguments, in: nil, in: world) {
      result = $0
    }
    pumpMain(until: { result != nil }, "スクリプトの戻り値")
    return try XCTUnwrap(result).get()
  }

  /// 面の中の条件 `script` が成り立つまで待つ。
  func wait(
    until script: String, _ message: String,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    XCTAssertTrue(
      try waitUntil(10) { try run(script) as? Bool == true },
      "10 秒以内に成立しない: \(message)（\(contents)）", file: file, line: line)
  }

  /// 面に出ている字と、画像の元の大きさ・置かれた大きさ。
  private var contents: String {
    let found = try? run(
      """
      const images = [...document.images].map((image) => {
        const { width, height } = image.getBoundingClientRect();
        return `画像 ${image.naturalWidth}×${image.naturalHeight}、置かれた大きさ ${width}×${height}`;
      });
      return [`字「${document.body.innerText.slice(0, 200)}」`, ...images].join("、");
      """)
    return found as? String ?? "面の中身を読めない"
  }

  /// 字 `word` の段落が見えるまで待つ（閉じた折りたたみの中の段落は見えていない）。
  func waitVisible(_ word: String, file: StaticString = #filePath, line: UInt = #line) throws {
    let isVisible = """
      [...document.querySelectorAll("p")].some(
        (p) => p.textContent.includes("\(word)") && p.checkVisibility())
      """
    try wait(until: "return \(isVisible)", "「\(word)」が見える", file: file, line: line)
  }

  /// 面に出ている字のすべて。
  func text() throws -> String {
    try XCTUnwrap(try run("return document.body.innerText") as? String)
  }

  /// 字 `word` の上端の、面の上端からの距離（px。字が無ければ nil）。
  func top(of word: String) throws -> Double? {
    try run(
      """
      const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
      while (walker.nextNode()) {
        const at = walker.currentNode.data.indexOf(word);
        if (at < 0) continue;
        const range = document.createRange();
        range.setStart(walker.currentNode, at);
        range.setEnd(walker.currentNode, at + word.length);
        return range.getBoundingClientRect().top;
      }
      return null;
      """, ["word": word]) as? Double
  }

  /// 本文の 1 行の高さ（px）。
  func lineHeight() throws -> Double {
    let height = try run("return parseFloat(getComputedStyle(document.body).lineHeight)")
    return try XCTUnwrap(height as? Double)
  }
}

extension MetalTextSurface {
  /// 本文 `text` の中の字 `word` の段が、見えている範囲の上端から何段下か（字が無ければ nil）。
  func rowsBelowTop(of word: String, in text: TextRope) -> Double? {
    flush()
    let whole = text.substring(NSRange(location: 0, length: text.length)) as NSString
    let found = whole.range(of: word)
    guard found.location != NSNotFound else { return nil }
    let count = text.lineCount
    return rows.unit(of: position(ofCharacter: found.location, in: text), lineCount: count)
      - rows.unit(of: viewport.top, lineCount: count)
  }

  /// 字 `word` の段を、見えている範囲の上端に置く。
  func scroll(to word: String, in text: TextRope) {
    let whole = text.substring(NSRange(location: 0, length: text.length)) as NSString
    scroll(to: position(ofCharacter: whole.range(of: word).location, in: text))
    flush()
  }

  private func position(ofCharacter offset: Int, in text: TextRope) -> RowPosition {
    let point = text.point(at: offset)
    return RowPosition(
      line: point.row, offset: rows.segment(ofColumn: point.column, line: point.row))
  }
}

@MainActor
extension OrbeTestCase {
  /// 同梱する本物の殻のページ（`app/rendered-view/`）を持つ整形表示の面。初めて文書を見せるまで WebKit は動かない。
  /// `make` は、同梱物の根から面を作る。
  func makeRenderedView(
    _ make: @MainActor (URL) -> RenderedView? = { RenderedView(root: $0) }
  ) throws -> RenderedView {
    try XCTUnwrap(make(Self.appResources))
  }

  /// 同梱する本物の殻のページを、これから作る `WindowController` の同梱物に加える。
  func bundleRenderedPage() throws {
    try FileManager.default.createSymbolicLink(
      at: try XCTUnwrap(BundledResources.root).appendingPathComponent("rendered-view"),
      withDestinationURL: Self.appResources.appendingPathComponent(
        "rendered-view", isDirectory: true))
  }

  private static var appResources: URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("app", isDirectory: true)
  }

  /// 根 `root`（省けばこのテストの隔離ディレクトリ）の連を、整形表示の面を持たせて窓に載せる。`makeView` は、同梱物の根から
  /// 面を作る。
  func hostRendered(
    root: String? = nil, makeView: @MainActor (URL) -> RenderedView? = { RenderedView(root: $0) }
  ) throws -> HostedRendered {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let view = try makeRenderedView(makeView)
    let tab = WorkspaceTab.alone(
      cwd: root ?? TestScratch.caseDir.path,
      editorSurfaces: EditorSurfaces(queriesRoot: nil, language: { .ja }, rendered: view))
    let window = try XCTUnwrap(hostEditor(tab, width: 900) as? OrbeWindowFake)
    window.isKey = true
    tab.group.view.editor.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    tab.group.editor.selectScreen(.files)
    addTeardownBlock { withExtendedLifetime(tab) {} }
    return HostedRendered(view: view, tab: tab, window: window)
  }

  /// 1 辺が `side` px の PNG 画像。
  func pngImage(side: Int) throws -> Data {
    let rep = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
  }

  /// Esc を押したイベント。
  func escapeKey(in window: NSWindow) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
      charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
  }
}

/// 127.0.0.1 の空いているポートで待ち、届いた接続を数えてすぐ閉じる。
final class ConnectionCounter: @unchecked Sendable {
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
