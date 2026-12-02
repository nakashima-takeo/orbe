import AppKit
import WebKit

/// `BrowserTabRuntime` の `WKNavigationDelegate` と遷移・オリジン検証。
extension BrowserTabRuntime: WKNavigationDelegate {
  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    guard !isInvalidated else {
      decisionHandler(.cancel)
      return
    }
    let isMainFrame = navigationAction.targetFrame?.isMainFrame == true
    let isMainOrNew = navigationAction.targetFrame?.isMainFrame ?? true
    let url = navigationAction.request.url
    let scheme = url?.scheme?.lowercased()
    if navigationAction.shouldPerformDownload {
      if canStartDownload?() ?? true, isAllowedSameOriginFrame(navigationAction.sourceFrame),
        let scheme, Self.allowedDownloadSchemes.contains(scheme)
      {
        if isMainOrNew, scheme == "http" || scheme == "https", let url,
          shouldInterceptMainFrameNavigation?(url, true) == true
        {
          decisionHandler(.cancel)
          return
        }
        decisionHandler(.download)
      } else {
        decisionHandler(.cancel)
      }
      return
    }
    if isMainOrNew {
      if scheme == "http" || scheme == "https" {
        if isMainFrame, let url,
          shouldInterceptMainFrameNavigation?(
            url, isAllowedSameOriginFrame(navigationAction.sourceFrame)) == true
        {
          clearUnstartedPendingNavigationIfMatching(url)
          decisionHandler(.cancel)
          return
        }
        decisionHandler(.allow)
      } else if isMainFrame,
        navigationAction.navigationType == .other,
        pendingNavigation?.allowsInternalBlankLoad == true,
        url?.absoluteString == "about:blank"
      {
        decisionHandler(.allow)
      } else {
        if isMainFrame,
          navigationAction.navigationType == .other
            || navigationAction.navigationType == .backForward
            || navigationAction.navigationType == .reload
        {
          clearUnstartedPendingNavigationIfMatching(url)
        }
        decisionHandler(.cancel)
      }
    } else if let scheme, Self.allowedSubframeSchemes.contains(scheme) {
      decisionHandler(.allow)
    } else {
      decisionHandler(.cancel)
    }
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
    decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
  ) {
    guard !isInvalidated else {
      decisionHandler(.cancel)
      return
    }
    let isAttachment = Self.isAttachmentContentDisposition(navigationResponse.response)
    if !navigationResponse.canShowMIMEType || isAttachment {
      let responseURL = navigationResponse.response.url
      let scheme = responseURL?.scheme?.lowercased()
      if canStartDownload?() ?? true, navigationResponse.isForMainFrame,
        let scheme, Self.allowedDownloadSchemes.contains(scheme)
      {
        markPendingNavigationConvertedToDownload(responseURL: responseURL)
        decisionHandler(.download)
      } else {
        decisionHandler(.cancel)
      }
      return
    }
    decisionHandler(.allow)
  }

  func webView(
    _ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload
  ) {
    guard !isInvalidated else {
      download.cancel(nil)
      return
    }
    let fallback = BrowserDownloadPath.fallbackFilename(for: navigationAction.request.url)
    onDownloadRequested?(download, fallback)
  }

  func webView(
    _ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload
  ) {
    guard !isInvalidated else {
      download.cancel(nil)
      return
    }
    let responseURL = navigationResponse.response.url
    guard isAllowedSameOriginFrame(download.originatingFrame) else {
      download.cancel(nil)
      if navigationResponse.isForMainFrame {
        finishDownloadConversion(in: webView, downloadURL: responseURL)
      }
      return
    }
    onDownloadRequested?(download, navigationResponse.response.suggestedFilename)
    if navigationResponse.isForMainFrame {
      finishDownloadConversion(in: webView, downloadURL: responseURL)
    }
  }

  func webView(
    _ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!
  ) {
    guard !isInvalidated else { return }
    guard let navigation else {
      syncNavigationState()
      return
    }
    if navigationMetadata[navigation]?.isSuperseded == true {
      return
    }
    if var pending = pendingNavigation, pending.matches(navigation) {
      pending.didStartProvisional = true
      pending.allowsInternalBlankLoad = false
      pendingNavigation = pending
    } else {
      let existingMeta = navigationMetadata[navigation]
      let requestedURL = existingMeta?.requestedURL ?? webView.url
      let isLocalHTML = existingMeta?.isLocalHTML ?? false
      let currentItem = webView.backForwardList.currentItem
      if existingMeta == nil {
        navigationMetadata[navigation] = NavigationMeta(
          requestedURL: requestedURL, isLocalHTML: isLocalHTML,
          initialBackForwardItem: currentItem,
          initialBackForwardURL: currentItem?.url)
      } else if !isLocalHTML, let requestedURL {
        lastRequestedURL = requestedURL
      }
      pendingNavigation = PendingNavigation(
        navigation: navigation, requestedURL: requestedURL,
        isLocalHTML: isLocalHTML, allowsInternalBlankLoad: false,
        allowsSameDocumentCompletion: false, didStartProvisional: true,
        initialBackForwardItem: currentItem)
    }
    recordLatestURLIfCurrent(for: navigation, in: webView)
    syncNavigationState()
  }

  func webView(
    _ webView: WKWebView,
    didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!
  ) {
    guard !isInvalidated, let navigation else { return }
    recordLatestURLIfCurrent(for: navigation, in: webView)
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    guard !isInvalidated else { return }
    let meta = navigation.flatMap { navigationMetadata.removeValue(for: $0) }
    let isCurrentPending =
      pendingNavigation == nil || pendingNavigation?.matches(navigation) == true
    let wasLocalHTML: Bool
    if isCurrentPending {
      wasLocalHTML = pendingNavigation?.isLocalHTML ?? meta?.isLocalHTML ?? false
      pendingNavigation = nil
    } else {
      wasLocalHTML = meta?.isLocalHTML ?? false
      syncUnstartedPendingBackForwardItem(from: webView)
    }

    // 後続遷移中は webView.url が未確定先を指し、loadHTMLString は backForwardList を更新しない。
    // 非 BFCache 履歴移動の失敗後は currentItem が未到達先へ張り付くため、開始時点から更新された場合のみ採用する。
    let committedTargetURL: URL?
    if isCurrentPending {
      committedTargetURL = webView.url
    } else if wasLocalHTML {
      committedTargetURL = meta?.requestedURL
    } else {
      let currentItem = webView.backForwardList.currentItem
      let updated = hasBackForwardItemUpdated(currentItem, since: meta)
      committedTargetURL = updated ? currentItem?.url : (meta?.latestURL ?? currentItem?.url)
    }

    consoleLog.handleDidCommit(url: committedTargetURL)
    dialogQueue.resetForNewDocument()
    applyCommittedTargetURL(
      committedTargetURL, wasLocalHTML: wasLocalHTML,
      isCurrentPending: isCurrentPending, in: webView)
    onDidCommitDocument?(committedTargetURL)
    syncWebViewStatus()
    notifyStateChange()
  }

  private func recordLatestURLIfCurrent(for navigation: WKNavigation, in webView: WKWebView) {
    guard pendingNavigation == nil || pendingNavigation?.matches(navigation) == true else { return }
    guard let liveURL = webView.url else { return }
    navigationMetadata.update(for: navigation) { meta in
      guard !meta.isSuperseded else { return }
      meta.latestURL = liveURL
    }
  }

  private func syncUnstartedPendingBackForwardItem(from webView: WKWebView) {
    guard var pending = pendingNavigation, !pending.didStartProvisional else { return }
    let currentItem = webView.backForwardList.currentItem
    pending.initialBackForwardItem = currentItem
    pendingNavigation = pending
    if let pendingNavigation = pending.navigation {
      navigationMetadata.update(for: pendingNavigation) { meta in
        meta.initialBackForwardItem = currentItem
        meta.initialBackForwardURL = currentItem?.url
      }
    }
  }

  private func hasBackForwardItemUpdated(
    _ currentItem: WKBackForwardListItem?, since meta: NavigationMeta?
  ) -> Bool {
    guard let currentItem else { return false }
    return currentItem !== meta?.initialBackForwardItem
      || currentItem.url != meta?.initialBackForwardURL
  }

  private func applyCommittedTargetURL(
    _ committedTargetURL: URL?, wasLocalHTML: Bool, isCurrentPending: Bool, in webView: WKWebView
  ) {
    let previousCommittedURL = committedPage?.url
    if let url = committedTargetURL, url.scheme?.lowercased() != "about" {
      startedFromEmptyTab = false
      committedPage = CommittedPage(url: url, isLocalHTML: wasLocalHTML)
      if isCurrentPending {
        lastRequestedURL = wasLocalHTML ? nil : url
      }
      applyURLState(url, isSecure: Self.isSecure(url, in: webView))
      if !wasLocalHTML, BrowserURLInput.isValidHTTPNavigationURL(url) {
        let liveTitle = (webView.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if url != previousCommittedURL {
          title = liveTitle
        } else if !liveTitle.isEmpty {
          title = liveTitle
        }
        onCommittedNavigation?(url, liveTitle.isEmpty ? nil : liveTitle)
      }
    } else {
      committedPage = nil
      if isCurrentPending {
        lastRequestedURL = nil
      }
      rawURL = ""
      displayURL = nil
      title = ""
    }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard !isInvalidated else { return }
    consoleLog.handleNavigationSettled()
    syncNavigationState()
    onNavigationFinish?()
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    guard !isInvalidated else { return }
    consoleLog.handleNavigationSettled()
    syncNavigationState()
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    guard !isInvalidated else { return }
    handleProvisionalNavigationFailure(navigation, error: error, in: webView)
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    guard !isInvalidated else { return }
    consoleLog.handleNavigationSettled()
    dialogQueue.cancelAll()
    pendingNavigation = nil
    navigationMetadata.removeAll()
    restoreLastRequestedURLToCommitted()
    isLoading = false
    estimatedProgress = 0
    if let committed = committedPage {
      applyURLState(committed.url, isSecure: Self.isSecure(committed.url, in: webView))
    } else if let requested = lastRequestedURL {
      applyURLState(requested, isSecure: false)
    }
    notifyStateChange()
  }

  static let allowedSubframeSchemes: Set<String> = [
    "http", "https", "about", "data", "blob",
  ]

  static let allowedDownloadSchemes: Set<String> = [
    "http", "https", "blob", "data",
  ]

  static func isAttachmentContentDisposition(_ response: URLResponse) -> Bool {
    guard let http = response as? HTTPURLResponse,
      let raw = http.value(forHTTPHeaderField: "Content-Disposition")
    else { return false }
    let dispositionType =
      raw.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
      .first?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    return dispositionType == "attachment"
  }

  static func isSecure(_ url: URL, in webView: WKWebView) -> Bool {
    url.scheme?.lowercased() == "https" && webView.hasOnlySecureContent
  }

  static func effectivePort(scheme: String, port: Int?) -> Int? {
    if let port, port > 0 { return port }
    switch scheme {
    case "http": return 80
    case "https": return 443
    default: return nil
    }
  }

  static func normalizedOriginHost(_ host: String) -> String {
    let lower = host.lowercased()
    if lower.hasPrefix("["), lower.hasSuffix("]"), lower.count >= 2 {
      return String(lower.dropFirst().dropLast())
    }
    return lower
  }

  static func isSameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
    guard let lhsScheme = lhs.scheme?.lowercased(),
      let rhsScheme = rhs.scheme?.lowercased(),
      lhsScheme == rhsScheme,
      let lhsHost = lhs.host, !lhsHost.isEmpty,
      let rhsHost = rhs.host, !rhsHost.isEmpty,
      normalizedOriginHost(lhsHost) == normalizedOriginHost(rhsHost)
    else { return false }
    return effectivePort(scheme: lhsScheme, port: lhs.port)
      == effectivePort(scheme: rhsScheme, port: rhs.port)
  }

  static func normalizedURLWithoutFragment(_ url: URL) -> URL? {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
      return nil
    }
    let scheme = components.scheme?.lowercased()
    components.scheme = scheme
    components.percentEncodedHost = components.percentEncodedHost?.lowercased()
    if let scheme, let port = components.port, port == effectivePort(scheme: scheme, port: nil) {
      components.port = nil
    }
    if components.percentEncodedPath.isEmpty {
      components.percentEncodedPath = "/"
    }
    components.percentEncodedFragment = nil
    return components.url
  }

  func isAllowedSameOriginFrame(_ frame: WKFrameInfo) -> Bool {
    frame.isMainFrame || isSameOriginAsMainFrame(frame.securityOrigin)
  }

  private func isSameOriginAsMainFrame(_ sourceOrigin: WKSecurityOrigin) -> Bool {
    guard let mainURL = committedURL ?? webView.url,
      let mainScheme = mainURL.scheme?.lowercased(),
      mainScheme == "http" || mainScheme == "https",
      let mainHost = mainURL.host, !mainHost.isEmpty
    else { return false }
    let sourceScheme = sourceOrigin.protocol.lowercased()
    let sourceHost = sourceOrigin.host
    guard !sourceScheme.isEmpty, !sourceHost.isEmpty,
      sourceScheme == mainScheme,
      Self.normalizedOriginHost(sourceHost) == Self.normalizedOriginHost(mainHost)
    else { return false }
    return Self.effectivePort(scheme: sourceScheme, port: sourceOrigin.port)
      == Self.effectivePort(scheme: mainScheme, port: mainURL.port)
  }
}
