import WebKit

/// `BrowserTabRuntime` の `WKUIDelegate`（新規ウィンドウ要求とビュー内 JS ダイアログ委譲）。
extension BrowserTabRuntime: WKUIDelegate {
  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    guard !isInvalidated,
      navigationAction.targetFrame == nil,
      let url = navigationAction.request.url,
      BrowserURLInput.isValidHTTPNavigationURL(url),
      navigationAction.sourceFrame.isMainFrame
        || isSameOriginAsMainFrame(navigationAction.sourceFrame.securityOrigin)
    else { return nil }
    if shouldInterceptMainFrameNavigation?(url) == true {
      return nil
    }
    lastRequestedURL = url
    let initialItem = webView.backForwardList.currentItem
    let allowsSameDocument = allowsSameDocumentLoadCompletion(to: url, in: webView)
    let navigation = webView.load(navigationAction.request)
    beginPendingNavigation(
      PendingNavigation(
        navigation: navigation, requestedURL: url,
        allowsSameDocumentCompletion: allowsSameDocument,
        initialBackForwardItem: initialItem))
    return nil
  }

  /// `WKSecurityOrigin` から JS ダイアログ見出し用の発信元ホスト表記を導出する。
  /// HTTP(S) 以外のスキーム・不透明オリジン・不正ホスト／ポート時は `nil` を返す。
  static func dialogOriginHost(protocol scheme: String, host: String, port: Int) -> String? {
    let lowerScheme = scheme.lowercased()
    guard lowerScheme == "http" || lowerScheme == "https",
      port == 0 || (1...65535).contains(port)
    else { return nil }
    let normalized = BrowserURLInput.normalizeDomain(host)
    guard !normalized.isEmpty else { return nil }
    let formattedHost = normalized.contains(":") ? "[\(normalized)]" : normalized
    let defaultPort = lowerScheme == "https" ? 443 : 80
    let withPort = port > 0 && port != defaultPort ? "\(formattedHost):\(port)" : formattedHost
    return BrowserURLInput.sanitizeForDisplay(withPort)
  }

  private func canHandleJSDialog(initiatedBy frame: WKFrameInfo) -> Bool {
    guard !isInvalidated, canPresentJSDialog?() == true else { return false }
    return frame.isMainFrame || isSameOriginAsMainFrame(frame.securityOrigin)
  }

  private func dialogOriginHost(for frame: WKFrameInfo) -> String? {
    let origin = frame.securityOrigin
    return Self.dialogOriginHost(protocol: origin.protocol, host: origin.host, port: origin.port)
  }

  func webView(
    _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void
  ) {
    guard canHandleJSDialog(initiatedBy: frame) else {
      completionHandler()
      return
    }
    dialogQueue.enqueue(
      kind: .alert(message: message), originHost: dialogOriginHost(for: frame)
    ) { _ in
      completionHandler()
    }
  }

  func webView(
    _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void
  ) {
    guard canHandleJSDialog(initiatedBy: frame) else {
      completionHandler(false)
      return
    }
    dialogQueue.enqueue(
      kind: .confirm(message: message), originHost: dialogOriginHost(for: frame)
    ) { response in
      switch response {
      case .ok: completionHandler(true)
      case .cancel: completionHandler(false)
      }
    }
  }

  func webView(
    _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
    defaultText: String?, initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping @MainActor (String?) -> Void
  ) {
    guard canHandleJSDialog(initiatedBy: frame) else {
      completionHandler(nil)
      return
    }
    dialogQueue.enqueue(
      kind: .prompt(message: prompt, defaultText: defaultText ?? ""),
      originHost: dialogOriginHost(for: frame)
    ) { response in
      switch response {
      case .ok(let text): completionHandler(text ?? "")
      case .cancel: completionHandler(nil)
      }
    }
  }
}
