import AppKit
import WebKit
import os

@MainActor
final class RenderedView: NSView {
  private static let responseLimit: TimeInterval = 1

  private(set) weak var client: RenderedDocument?
  private var number = 0
  private let page: RenderedPage
  private let images: RenderedImages
  private var web: RenderedWebView?
  private var loading: Task<Void, any Error>?
  private var didLoad: CheckedContinuation<Void, any Error>?
  private var isLoaded = false
  private var clearing: Task<Void, Never>?
  private var preparing: Task<Void, any Error>?
  private var hasLeftovers = false
  private var drawingCount = 0
  private let drawingLimit: TimeInterval
  private lazy var deadline = RenderedDeadline(of: self, limit: drawingLimit) { [weak self] in
    Log.editor.warning("rendered view did not finish drawing in time")
    self?.fail()
  }
  private let memoryLimit: UInt64
  private lazy var memoryGuard = RenderedMemoryGuard(limit: memoryLimit) { [weak self] in
    guard let self, client != nil || clearing != nil else { return nil }
    return web
  }

  init?(root: URL?, drawingLimit: TimeInterval = 10, memoryLimit: UInt64 = 2 << 30) {
    guard let page = RenderedPage(root: root) else { return nil }
    self.page = page
    self.drawingLimit = drawingLimit
    self.memoryLimit = memoryLimit
    images = RenderedImages(page: page)
    super.init(frame: .zero)
    wantsLayer = true
    autoresizingMask = []
    images.document = { [weak self] number in self?.client(at: number)?.document.url }
    images.picture = { [weak self] number, version in
      self?.client(at: number)?.picture(version: version)
    }
    images.onChange = { [weak self] references in
      guard let self, let client else { return }
      call("OrbeView.reload", ["references": references], for: client)
    }
  }
  required init?(coder: NSCoder) { fatalError("not supported") }

  override var isFlipped: Bool { true }
  override var isOpaque: Bool { true }
  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() {
    layer?.backgroundColor = Theme.Color.bgBase.cgColor
  }

  var responder: NSView { web ?? self }

  var isVisible: Bool { window != nil && !isHiddenOrHasHiddenAncestor }

  func lend(to document: RenderedDocument) {
    client?.release()
    turn(to: document)
    if web == nil { makeWebView() }
    memoryGuard.start()
    preparing = Task { try await prepare() }
  }

  func giveBack(from document: RenderedDocument) {
    guard client === document else { return }
    turn(to: nil)
    clear()
    removeFromSuperview()
  }

  func documentDidMove(_ document: RenderedDocument) {
    guard client === document else { return }
    images.documentDidMove(to: document.document.url)
  }

  private func turn(to document: RenderedDocument?) {
    client = document
    number += 1
    hasLeftovers = web != nil
    drawingCount = 0
    deadline.stop()
    images.follow(document?.document.url)
    web?.alphaValue = 0
  }

  private func client(at number: Int) -> RenderedDocument? {
    number == self.number ? client : nil
  }

  private func clear() {
    guard isLoaded, clearing == nil else { return }
    if let footprint = process?.footprint, footprint > memoryLimit / 2 { return discardProcess() }
    let answer = Task { _ = try? await ask("OrbeView.clear()", [:]) }
    clearing = Task { [weak web] in
      let isResponsive = await answer.ends(within: Self.responseLimit)
      clearing = nil
      guard !isResponsive, let web, web === self.web else { return }
      Log.editor.warning("rendered view does not respond")
      discardProcess()
    }
  }

  private func prepare() async throws {
    await clearing?.value
    try await loading?.value
    try await ask("await OrbeView.prepare()", [:])
  }

  private func waitPrepared() async throws {
    while let awaited = preparing {
      let result = await awaited.result
      if awaited == preparing { return try result.get() }
    }
  }

  private func fail() {
    if isVisible { client?.viewDidFail() }
    client?.release()
  }

  func show(
    _ function: String, _ content: () -> [String: Any], for document: RenderedDocument
  ) async throws {
    let number = number
    func check() throws {
      try Task.checkCancellation()
      guard client === document, number == self.number else { throw CancellationError() }
    }
    do {
      try check()
      try await waitPrepared()
      try check()
      try await draw(function, content(), for: number)
      try check()
      web?.alphaValue = 1
    } catch {
      try check()
      Log.editor.error(
        """
        rendered view failed: \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
      discard()
      throw error
    }
  }

  private func draw(_ function: String, _ content: [String: Any], for number: Int) async throws {
    hasLeftovers = false
    if drawingCount == 0 { deadline.start() }
    drawingCount += 1
    defer {
      if number == self.number {
        drawingCount -= 1
        if drawingCount == 0 { deadline.stop() } else { deadline.start() }
      }
    }
    try await ask(
      "await \(function)(argument)", ["argument": content.merging(["number": number]) { $1 }])
  }

  func call(_ function: String, _ arguments: [String: Any], for document: RenderedDocument) {
    guard client === document, isLoaded else { return }
    web?.callAsyncJavaScript(
      "\(function)(argument)",
      arguments: ["argument": arguments.merging(["number": number]) { $1 }],
      in: nil, in: RenderedPage.world)
  }

  private func ask(_ script: String, _ arguments: [String: Any]) async throws {
    try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, any Error>) in
      guard let web else { return reply.resume(throwing: CancellationError()) }
      web.callAsyncJavaScript(script, arguments: arguments, in: nil, in: RenderedPage.world) {
        reply.resume(with: $0.map { _ in })
      }
    }
  }

  private func makeWebView() {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    configuration.setURLSchemeHandler(images, forURLScheme: RenderedPage.scheme)
    configuration.userContentController.addUserScript(
      WKUserScript(
        source: page.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true,
        in: RenderedPage.world))
    configuration.userContentController.add(
      RenderedMessages(view: self), contentWorld: RenderedPage.world, name: "orbe")
    let web = RenderedWebView(frame: bounds, configuration: configuration)
    web.navigationDelegate = self
    web.owner = self
    web.allowsLinkPreview = false
    web.autoresizingMask = [.width, .height]
    web.alphaValue = 0
    addSubview(web)
    self.web = web
    hasLeftovers = false
    loading = Task { try await load(web) }
  }

  private func load(_ web: RenderedWebView) async throws {
    let rules = try await RenderedPage.compiledRules()
    guard web === self.web else { throw CancellationError() }
    web.configuration.userContentController.add(rules)
    try await withCheckedThrowingContinuation { continuation in
      didLoad = continuation
      web.load(URLRequest(url: RenderedPage.url))
    }
    isLoaded = true
  }

  private func finishLoading(_ result: Result<Void, any Error>) {
    didLoad.take()?.resume(with: result)
  }

  private func discard() {
    isLoaded = false
    fail()
    discardWebView()
  }

  private var process: RenderedProcess? { web.flatMap { RenderedProcess(of: $0) } }

  private func discardProcess() {
    process?.terminate()
    discardWebView()
  }

  private func discardWebView() {
    let old = web
    web = nil
    loading = nil
    isLoaded = false
    finishLoading(.failure(URLError(.cancelled)))
    if client != nil {
      makeWebView()
      preparing = Task { try await prepare() }
      if window?.firstResponder === old { window?.makeFirstResponder(web) }
    }
    old?.removeFromSuperview()
  }

  fileprivate func didReceive(_ message: [String: Any]) {
    guard message["number"] as? Int == number, let kind = message["kind"] as? String else { return }
    client?.didReceive(kind, message, at: point(of: message))
  }

  private func point(of message: [String: Any]) -> NSPoint? {
    guard let web, let x = message["x"] as? Double, let y = message["y"] as? Double else {
      return nil
    }
    return web.convert(NSPoint(x: x, y: web.isFlipped ? y : web.bounds.height - y), to: nil)
  }
}

extension RenderedView: WKNavigationDelegate {
  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
  ) async -> WKNavigationActionPolicy {
    didLoad != nil && navigationAction.request.url == RenderedPage.url ? .allow : .cancel
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    finishLoading(.success(()))
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error)
  {
    finishLoading(.failure(error))
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: any Error
  ) {
    finishLoading(.failure(error))
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    guard webView === web else { return }
    if hasLeftovers { discardWebView() } else { discard() }
  }
}

private final class RenderedMessages: NSObject, WKScriptMessageHandler {
  private weak var view: RenderedView?

  init(view: RenderedView) {
    self.view = view
  }

  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard let body = message.body as? [String: Any] else { return }
    view?.didReceive(body)
  }
}

final class RenderedWebView: WKWebView {
  fileprivate weak var owner: RenderedView?

  override func performKeyEquivalent(with event: NSEvent) -> Bool { false }

  override func keyDown(with event: NSEvent) {
    if event.keyCode == 53, owner?.client?.host?.consumeEscape() == true { return }
    super.keyDown(with: event)
  }

  override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
    super.willOpenMenu(menu, with: event)
    menu.removeAllItems()
    owner?.client?.host?.renderedContextMenu().items.forEach {
      $0.menu?.removeItem($0)
      $0.target = self
      menu.addItem($0)
    }
  }

  override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}
}
