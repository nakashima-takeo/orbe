import AppKit
import WebKit

/// 整形表示の面。アプリに 1 枚だけ在り、見えている pane が、見せる文書（`RenderedDocument`）のために借りる。
///
/// 殻のページは初めて借りられたときに読み込み、以後は中身だけを替える。借りられてから中身が整うまで（と、描画の子プロセスが
/// 終わってから次に借りられるまで）は、地の色だけを見せる。WebKit の描画を止めないよう、中身は `isHidden` ではなく不透明度で隠す。
///
/// 描画が固まる場合は 2 つに分けて扱う。中身を描き終えない（描けない）ときは、借り手に面を返させる。描画の子プロセスが応えない
/// ときは、子プロセスを終わらせ、面を捨てて作り直す。別の子プロセスで描く GPU の側が固まった場合は、面を作り直しても解けない。
///
/// 面を使っている間は、描画の子プロセスのメモリも見張る（`RenderedMemoryGuard`）。返されたときに多く使っていれば、固まって
/// いなくても、子プロセスを終わらせて面を捨てる。
@MainActor
final class RenderedView: NSView {
  /// 「空にする」に応えるのを待つ上限（秒）。
  private static let responseLimit: TimeInterval = 1

  /// 面を借りている文書。
  private(set) weak var client: RenderedDocument?
  /// 借りた回の番号。前の回への返事と知らせを見分ける。
  private var number = 0
  private let page: RenderedPage
  private let images: RenderedImages
  private var web: RenderedWebView?
  private var loading: Task<Void, any Error>?
  private var didLoad: CheckedContinuation<Void, any Error>?
  /// 殻のページを読み込み終えた。
  private var isLoaded = false
  /// 返された面を空にしている。
  private var clearing: Task<Void, Never>?
  /// 貸した面を用意している。
  private var preparing: Task<Void, any Error>?
  /// 前に借りていた文書の残りが、面に在りうる。その間に子プロセスが終わっても、今の借り手のせいではない。
  private var hasLeftovers = false
  /// 描き終えるのを待っている中身の数。
  private var drawingCount = 0
  private let drawingLimit: TimeInterval
  private lazy var deadline = RenderedDeadline(of: self, limit: drawingLimit) { [weak self] in
    NSLog("[editor] rendered view did not finish drawing in time")
    self?.fail()
  }
  private let memoryLimit: UInt64
  private lazy var memoryGuard = RenderedMemoryGuard(limit: memoryLimit) { [weak self] in
    guard let self, client != nil || clearing != nil else { return nil }
    return web
  }

  /// 同梱物の根 `root` に殻のページの資源が無ければ nil（整形表示を持たない構成）。`drawingLimit` は、中身を描き終えるのを待つ
  /// 上限（秒）。`memoryLimit` は、描画の子プロセスに許すメモリ（バイト）。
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

  /// 焦点の受け口（まだ借りられたことが無ければ面自身）。
  var responder: NSView { web ?? self }

  /// 画面に見えているか。
  var isVisible: Bool { window != nil && !isHiddenOrHasHiddenAncestor }

  // MARK: - 貸し借り

  /// 面を `document` に貸す。前の借り手からは取り上げる。
  func lend(to document: RenderedDocument) {
    client?.release()
    turn(to: document)
    if web == nil { makeWebView() }
    memoryGuard.start()
    preparing = Task { try await prepare() }
  }

  /// `document` が面を返す。今の借り手でなければ何もしない。
  func giveBack(from document: RenderedDocument) {
    guard client === document else { return }
    turn(to: nil)
    clear()
    removeFromSuperview()
  }

  /// `document` の文書の場所が替わった。今の借り手でなければ何もしない。
  func documentDidMove(_ document: RenderedDocument) {
    guard client === document else { return }
    images.documentDidMove(to: document.document.url)
  }

  /// 借り手を `document` に替える（nil なら無くす）。
  private func turn(to document: RenderedDocument?) {
    client = document
    number += 1
    hasLeftovers = web != nil
    drawingCount = 0
    deadline.stop()
    images.follow(document?.document.url)
    web?.alphaValue = 0
  }

  /// 借りた回 `number` の借り手（今の回でなければ nil）。
  private func client(at number: Int) -> RenderedDocument? {
    number == self.number ? client : nil
  }

  /// 面を空にする。応えなければ、描画の子プロセスが固まっているので、終わらせて面を捨てる。メモリを上限の半分より多く使っていれば、
  /// 空にせずに終わらせて捨てる——前の文書の画像は、消してもすぐには解放されず、次の文書の分と合わせて上限を超えうる。
  private func clear() {
    guard isLoaded, clearing == nil else { return }
    if let footprint = process?.footprint, footprint > memoryLimit / 2 { return discardProcess() }
    let answer = Task { _ = try? await ask("OrbeView.clear()", [:]) }
    clearing = Task { [weak web] in
      let isResponsive = await answer.ends(within: Self.responseLimit)
      clearing = nil
      guard !isResponsive, let web, web === self.web else { return }
      NSLog("[editor] rendered view does not respond")
      discardProcess()
    }
  }

  /// 貸した面を用意する——前の「空にする」が済み、殻のページが読み込まれ、空の状態が画面に載るのを待つ。前の文書で固まった描画が
  /// 解けるのを待つ時間は、次の文書の時限に数えない。
  private func prepare() async throws {
    await clearing?.value
    try await loading?.value
    try await ask("await OrbeView.prepare()", [:])
  }

  /// 貸した面の用意が済むのを待つ。待つ間に面が作り直されたら、新しい面の用意を待ち直す。
  private func waitPrepared() async throws {
    while let awaited = preparing {
      let result = await awaited.result
      if awaited == preparing { return try result.get() }
    }
  }

  /// 見えている借り手には失敗を知らせ、面を返させる。見えていない借り手は、次に見えたときに借り直す。
  private func fail() {
    if isVisible { client?.viewDidFail() }
    client?.release()
  }

  // MARK: - 中身

  /// 面の関数 `function` で `document` の中身を入れ、描き終えたら見せる。貸した面の用意を待ってから、関数に渡す値 `content` を
  /// 取得する。待つ間に借り手が替わったか、取り消されたら `CancellationError`。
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
      NSLog("%@", "[editor] rendered view failed: \(error)")
      discard()
      throw error
    }
  }

  /// 面の関数 `function` を呼び、描き終えるのを待つ。時限は、先に頼んだ中身を待つ間も数え続け、1 つ描き終えるたびに 0 に戻す——
  /// 固まった面に本文の変更が続けて届いても、数え直さない。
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

  /// 見せている中身への操作 `function` を頼む。`document` が借り手でないか、殻のページがまだ無ければ何もしない。
  func call(_ function: String, _ arguments: [String: Any], for document: RenderedDocument) {
    guard client === document, isLoaded else { return }
    web?.callAsyncJavaScript(
      "\(function)(argument)",
      arguments: ["argument": arguments.merging(["number": number]) { $1 }],
      in: nil, in: RenderedPage.world)
  }

  /// 面にスクリプト `script` を頼み、返事を待つ。待つ間、面を保持しない——保持すると、返事の来ない面を捨てても解放されない。
  private func ask(_ script: String, _ arguments: [String: Any]) async throws {
    try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, any Error>) in
      guard let web else { return reply.resume(throwing: CancellationError()) }
      web.callAsyncJavaScript(script, arguments: arguments, in: nil, in: RenderedPage.world) {
        reply.resume(with: $0.map { _ in })
      }
    }
  }

  // MARK: - 殻のページ

  /// 面を作り、殻のページを読み込み始める。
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

  /// 今の借り手の中身で描画の子プロセスが終わったか、殻のページが働かないときに呼ぶ。借り手に面を返させて、面を捨て、次に
  /// 借りられたときに作り直す。見えている借り手には失敗を知らせる——同じ文書を自動で開き直すと、落ちることを繰り返す。知らせるのは
  /// 捨てる前——先に捨てると、面の持つ焦点が窓へ落ち、替わりの見せ方へ移らない。
  private func discard() {
    isLoaded = false
    fail()
    discardWebView()
  }

  /// 描画の子プロセス（番号を得られなければ nil）。
  private var process: RenderedProcess? { web.flatMap { RenderedProcess(of: $0) } }

  /// 描画の子プロセスを終わらせ、面を捨てる。
  private func discardProcess() {
    process?.terminate()
    discardWebView()
  }

  /// 面を捨てる。借り手がいれば作り直して用意し、前の面が持っていた焦点を移す。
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

  /// 描く側からの知らせ `message`。前の回の知らせは捨てる。
  fileprivate func didReceive(_ message: [String: Any]) {
    guard message["number"] as? Int == number, let kind = message["kind"] as? String else { return }
    client?.didReceive(kind, message, at: point(of: message))
  }

  /// 知らせの、窓の座標でのポインタの位置。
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

/// 描く側の知らせを面へ渡す。WebKit は受け手を強く持つので、面を弱く持って循環を断つ。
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

/// 整形表示の WebKit の面。WebKit は ⌘ つきのキーをすべて受け取り、右クリックの項目とドロップも自分で扱うので、どれも Orbe の
/// 決まりに戻す。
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
