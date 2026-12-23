import AppKit
import WebKit

/// 整形表示の面。アプリに 1 枚だけ在り、見えている pane が、見せる文書（`RenderedDocument`）のために借りる。
///
/// 殻のページは初めて借りられたときに読み込み、以後は中身だけを替える。借りられてから中身が整うまで（と、描画の子プロセスが
/// 終わってから次に借りられるまで）は、地の色だけを見せる。WebKit の描画を止めないよう、中身は `isHidden` ではなく不透明度で隠す。
@MainActor
final class RenderedView: NSView {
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

  /// 同梱物の根 `root` に殻のページの資源が無ければ nil（整形表示を持たない構成）。
  init?(root: URL?) {
    guard let page = RenderedPage(root: root) else { return nil }
    self.page = page
    images = RenderedImages(page: page)
    super.init(frame: .zero)
    wantsLayer = true
    autoresizingMask = []
    images.document = { [weak self] number in
      guard let self, number == self.number else { return nil }
      return client?.document.url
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
    client = document
    number += 1
    images.follow(document.document.url)
    let web = web ?? makeWebView()
    web.alphaValue = 0
    if loading == nil { loading = Task { try await load(web) } }
  }

  /// `document` が面を返す。今の借り手でなければ何もしない。
  func giveBack(from document: RenderedDocument) {
    guard client === document else { return }
    client = nil
    images.follow(nil)
    number += 1
    web?.alphaValue = 0
    if isLoaded { run("OrbeView.clear()", [:]) }
    removeFromSuperview()
  }

  /// `document` の文書の場所が替わった。今の借り手でなければ何もしない。
  func documentDidMove(_ document: RenderedDocument) {
    guard client === document else { return }
    images.documentDidMove(to: document.document.url)
  }

  // MARK: - 中身

  /// `document` の中身を入れ、位置が合って描き終えたら見せる。殻のページを読み込み終えるまで待ってから、中身 `content` を取得する。
  /// 待つ間に借り手が替わったか、取り消されたら `CancellationError`。
  func show(
    _ content: () -> [String: Any], for document: RenderedDocument
  ) async throws {
    let number = number
    func check() throws {
      try Task.checkCancellation()
      guard client === document, number == self.number else { throw CancellationError() }
    }
    do {
      try check()
      try await loading?.value
      try check()
      _ = try await web?.callAsyncJavaScript(
        "await OrbeView.show(page)",
        arguments: ["page": content().merging(["number": number]) { $1 }], in: nil,
        contentWorld: RenderedPage.world)
      try check()
      web?.alphaValue = 1
    } catch {
      try check()
      NSLog("%@", "[editor] rendered view failed: \(error)")
      discard()
      throw error
    }
  }

  /// 見せている中身への操作 `function` を頼む。`document` が借り手でないか、殻のページがまだ無ければ何もしない。
  func call(_ function: String, _ arguments: [String: Any], for document: RenderedDocument) {
    guard client === document, isLoaded else { return }
    run("\(function)(argument)", ["argument": arguments.merging(["number": number]) { $1 }])
  }

  private func run(_ script: String, _ arguments: [String: Any]) {
    web?.callAsyncJavaScript(script, arguments: arguments, in: nil, in: RenderedPage.world)
  }

  // MARK: - 殻のページ

  private func makeWebView() -> RenderedWebView {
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
    addSubview(web)
    self.web = web
    return web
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

  /// 描画の子プロセスが終わったか、殻のページが働かない。面の中身を捨て、次に借りられたときに作り直す。見えている借り手には
  /// 失敗を知らせる——同じ文書を自動で開き直すと、落ちることを繰り返す。知らせるのは捨てる前——先に捨てると、面の持つ焦点が窓へ
  /// 落ち、替わりの見せ方へ移らない。
  private func discard() {
    isLoaded = false
    if isVisible { client?.viewDidFail() }
    client?.release()
    number += 1
    web?.removeFromSuperview()
    web = nil
    loading = nil
    finishLoading(.failure(URLError(.cancelled)))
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
    discard()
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
