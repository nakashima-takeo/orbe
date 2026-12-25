import AppKit
import OrbeEditorCore
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

@MainActor
struct HostedRendered {
  let view: RenderedView
  let tab: WorkspaceTab
  let window: OrbeWindowFake
  var pane: EditorPaneView { tab.group.view.editor }
  var session: EditorSession { tab.group.editor }

  @discardableResult
  func show(_ url: URL, file: StaticString = #filePath, line: UInt = #line) throws
    -> EditorDocument
  {
    let document = try session.open(url, as: .pinned, countsAsOpened: true)
    waitShown(file: file, line: line)
    return document
  }

  func waitShown(file: StaticString = #filePath, line: UInt = #line) {
    view.waitShown(in: pane, file: file, line: line)
  }

  func setForm(_ form: DocumentForm, file: StaticString = #filePath, line: UInt = #line) {
    pane.shell.performFileAction(.show(form))
    pane.layoutSubtreeIfNeeded()
    if form == .rendered { waitShown(file: file, line: line) }
  }

  func scroll(to word: String, file: StaticString = #filePath, line: UInt = #line) throws {
    let stack = session.documentStack(of: try XCTUnwrap(session.activeDocument))
    let before = stack.place
    let top = try XCTUnwrap(try view.top(of: word), "\(word) が面に在る", file: file, line: line)
    try view.run("document.scrollingElement.scrollTop += top", ["top": top])
    pumpMain(until: { stack.place != before }, "読んでいる所が届く", file: file, line: line)
  }

  func press(link text: String, file: StaticString = #filePath, line: UInt = #line) throws {
    let pressed = try view.run(
      """
      const link = [...document.querySelectorAll("a")].find((a) => a.textContent === text);
      link?.click();
      return Boolean(link);
      """, ["text": text])
    XCTAssertEqual(pressed as? Bool, true, "リンク「\(text)」が面に在る", file: file, line: line)
  }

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
  func waitShown(
    in pane: EditorPaneView, file: StaticString = #filePath, line: UInt = #line
  ) {
    pane.layoutSubtreeIfNeeded()
    pumpMain(
      until: { pane.rendered?.isShown == true && self.responder.alphaValue == 1 }, timeout: 30,
      "整形表示の中身が見える", file: file, line: line)
  }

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

  func wait(
    until script: String, _ message: String,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    XCTAssertTrue(
      try waitUntil(10) { try run(script) as? Bool == true },
      "10 秒以内に成立しない: \(message)（\(contents)）", file: file, line: line)
  }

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

  func waitVisible(_ word: String, file: StaticString = #filePath, line: UInt = #line) throws {
    let isVisible = """
      [...document.querySelectorAll("p")].some(
        (p) => p.textContent.includes("\(word)") && p.checkVisibility())
      """
    try wait(until: "return \(isVisible)", "「\(word)」が見える", file: file, line: line)
  }

  func text() throws -> String {
    try XCTUnwrap(try run("return document.body.innerText") as? String)
  }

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

  func lineHeight() throws -> Double {
    let height = try run("return parseFloat(getComputedStyle(document.body).lineHeight)")
    return try XCTUnwrap(height as? Double)
  }
}

extension MetalTextSurface {
  func rowsBelowTop(of word: String, in text: TextRope) -> Double? {
    flush()
    let whole = text.substring(NSRange(location: 0, length: text.length)) as NSString
    let found = whole.range(of: word)
    guard found.location != NSNotFound else { return nil }
    let count = text.lineCount
    return rows.unit(of: position(ofCharacter: found.location, in: text), lineCount: count)
      - rows.unit(of: viewport.top, lineCount: count)
  }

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
  func makeRenderedView(
    _ make: @MainActor (URL) -> RenderedView? = { RenderedView(root: $0) }
  ) throws -> RenderedView {
    try XCTUnwrap(make(Self.appResources))
  }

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

  func pngImage(side: Int) throws -> Data {
    let rep = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
  }

  func escapeKey(in window: NSWindow) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
      charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
  }
}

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
