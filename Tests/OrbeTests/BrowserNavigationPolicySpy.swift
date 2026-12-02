import Foundation
import WebKit

@testable import Orbe

/// 本番 `BrowserTabRuntime` の `WKNavigationDelegate` 判定（アクション・レスポンス・ダウンロード切替を含む）を
/// 丸ごと転送しつつ、テストから `.cancel` / `.download` 返却値と各フェーズ到達をイベント駆動観測する薄いラッパー。
@MainActor
final class BrowserNavigationPolicySpy: NSObject, WKNavigationDelegate {
  struct ActionDecision {
    let url: URL?
    let shouldPerformDownload: Bool
    let isMainFrameSource: Bool
    let policy: WKNavigationActionPolicy
  }

  struct ResponseDecision {
    let url: URL?
    let isForMainFrame: Bool
    let canShowMIMEType: Bool
    let policy: WKNavigationResponsePolicy
  }

  weak var target: BrowserTabRuntime?
  var capturedMainFrame: WKFrameInfo?
  var decisions: [(url: URL?, policy: WKNavigationActionPolicy)] = []
  var actionDecisions: [ActionDecision] = []
  var responseDecisions: [ResponseDecision] = []
  var responseDownloadCount = 0
  var provisionalStartCount = 0
  var redirectCount = 0
  var commitCount = 0
  var finishCount = 0
  var failCount = 0
  var failProvisionalCount = 0
  var onBeforeDecidePolicy: ((WKNavigationAction) -> Void)?
  var overrideActionPolicy: ((WKNavigationAction) -> WKNavigationActionPolicy?)?
  var deferDecision: ((WKNavigationAction, @escaping @MainActor () -> Void) -> Bool)?
  var deferResponseDecision: ((WKNavigationResponse, @escaping @MainActor () -> Void) -> Bool)?
  var onBeforeDidStartProvisional: ((WKNavigation) -> Void)?
  var onDidStartProvisional: ((WKNavigation) -> Void)?
  var onBeforeDidCommit: ((WKNavigation) -> Void)?
  var onDidFail: (() -> Void)?
  var onDidFailProvisional: ((WKNavigation) -> Void)?

  init(target: BrowserTabRuntime) {
    self.target = target
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    onBeforeDecidePolicy?(navigationAction)
    if navigationAction.sourceFrame.isMainFrame {
      capturedMainFrame = navigationAction.sourceFrame
    }
    let url = navigationAction.request.url
    let shouldDownload = navigationAction.shouldPerformDownload
    let isMainSource = navigationAction.sourceFrame.isMainFrame
    if let overridden = overrideActionPolicy?(navigationAction) {
      decisionHandler(overridden)
      return
    }
    guard let target else {
      decisionHandler(.cancel)
      return
    }
    let proceed: @MainActor () -> Void = {
      target.webView(webView, decidePolicyFor: navigationAction) { policy in
        self.decisions.append((url: url, policy: policy))
        self.actionDecisions.append(
          ActionDecision(
            url: url, shouldPerformDownload: shouldDownload,
            isMainFrameSource: isMainSource, policy: policy))
        decisionHandler(policy)
      }
    }
    if deferDecision?(navigationAction, proceed) == true {
      return
    }
    proceed()
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
    decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
  ) {
    guard let target else {
      decisionHandler(.cancel)
      return
    }
    let url = navigationResponse.response.url
    let isForMainFrame = navigationResponse.isForMainFrame
    let canShow = navigationResponse.canShowMIMEType
    let proceed: @MainActor () -> Void = {
      target.webView(webView, decidePolicyFor: navigationResponse) { policy in
        self.responseDecisions.append(
          ResponseDecision(
            url: url, isForMainFrame: isForMainFrame, canShowMIMEType: canShow, policy: policy))
        decisionHandler(policy)
      }
    }
    if deferResponseDecision?(navigationResponse, proceed) == true {
      return
    }
    proceed()
  }

  func webView(
    _ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload
  ) {
    target?.webView(webView, navigationAction: navigationAction, didBecome: download)
  }

  func webView(
    _ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload
  ) {
    responseDownloadCount += 1
    target?.webView(webView, navigationResponse: navigationResponse, didBecome: download)
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    if let navigation { onBeforeDidStartProvisional?(navigation) }
    provisionalStartCount += 1
    target?.webView(webView, didStartProvisionalNavigation: navigation)
    if let navigation { onDidStartProvisional?(navigation) }
  }

  func webView(
    _ webView: WKWebView,
    didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!
  ) {
    redirectCount += 1
    target?.webView(webView, didReceiveServerRedirectForProvisionalNavigation: navigation)
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    if let navigation { onBeforeDidCommit?(navigation) }
    commitCount += 1
    target?.webView(webView, didCommit: navigation)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    finishCount += 1
    target?.webView(webView, didFinish: navigation)
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    failCount += 1
    target?.webView(webView, didFail: navigation, withError: error)
    onDidFail?()
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    failProvisionalCount += 1
    target?.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
    if let navigation { onDidFailProvisional?(navigation) }
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    target?.webViewWebContentProcessDidTerminate(webView)
  }
}

/// 本番 `BrowserTabRuntime` の `WKUIDelegate` へ丸ごと転送しつつ、
/// `createWebViewWith`（`target="_blank"` / `window.open`）の実到達をイベント駆動観測する薄いラッパー。
@MainActor
final class BrowserUIDelegateSpy: NSObject, WKUIDelegate {
  weak var target: BrowserTabRuntime?
  var createWebViewRequests: [URL?] = []

  init(target: BrowserTabRuntime) {
    self.target = target
  }

  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    createWebViewRequests.append(navigationAction.request.url)
    return target?.webView(
      webView, createWebViewWith: configuration, for: navigationAction,
      windowFeatures: windowFeatures)
  }

  func webView(
    _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void
  ) {
    guard let target else {
      completionHandler()
      return
    }
    target.webView(
      webView, runJavaScriptAlertPanelWithMessage: message, initiatedByFrame: frame,
      completionHandler: completionHandler)
  }

  func webView(
    _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void
  ) {
    guard let target else {
      completionHandler(false)
      return
    }
    target.webView(
      webView, runJavaScriptConfirmPanelWithMessage: message, initiatedByFrame: frame,
      completionHandler: completionHandler)
  }

  func webView(
    _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
    defaultText: String?, initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping @MainActor (String?) -> Void
  ) {
    guard let target else {
      completionHandler(nil)
      return
    }
    target.webView(
      webView, runJavaScriptTextInputPanelWithPrompt: prompt, defaultText: defaultText,
      initiatedByFrame: frame, completionHandler: completionHandler)
  }
}

/// `WKUIDelegate.createWebViewWith` の URL 検証ガードを WebKit 側の事前拒否に依存せず決定論的に通す最小スタブ。
@MainActor
final class TargetBlankNavigationActionFake: WKNavigationAction {
  private let fakeRequest: URLRequest
  private let fakeSourceFrame: WKFrameInfo

  init(url: URL, sourceFrame: WKFrameInfo) {
    self.fakeRequest = URLRequest(url: url)
    self.fakeSourceFrame = sourceFrame
    super.init()
  }

  override var request: URLRequest { fakeRequest }
  override var sourceFrame: WKFrameInfo { fakeSourceFrame }
  override var targetFrame: WKFrameInfo? { nil }
}
