import AppKit
import WebKit

@testable import Orbe

/// `visual-check` 撮影専用の `WKWebView` 静止画合成ヘルパー。
/// 非表示 borderless `NSWindow` 上では `cacheDisplay(in:to:)` が `WKWebView` を白紙で描くため、
/// `WKWebView.takeSnapshot(with:)` で取得した画像を `contentView` の `newTabHost` 直下へ一時配置して合成する。
@MainActor
final class BrowserWebSnapshotOverlay {
  private weak var browser: BrowserLayerView?
  private var imageView: NSImageView?
  private var generation = 0

  init(browser: BrowserLayerView) {
    self.browser = browser
  }

  /// 現在の `WKWebView` 表示内容を撮影し、`newTabHost` の背面へ一時合成する。
  func capture(completion: @escaping @MainActor (Bool) -> Void) {
    guard let browser, let targetWebView = browser.webView else {
      completion(false)
      return
    }
    generation &+= 1
    let token = generation
    targetWebView.takeSnapshot(with: nil) { [weak self, weak targetWebView] image, error in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self, self.generation == token,
            let browser = self.browser,
            let targetWebView, browser.webView === targetWebView,
            error == nil, let image
          else {
            completion(false)
            return
          }
          let overlay = self.imageView ?? NSImageView()
          overlay.imageScaling = .scaleAxesIndependently
          overlay.image = image
          overlay.frame = browser.contentView.bounds
          overlay.autoresizingMask = [.width, .height]
          if overlay.superview !== browser.contentView {
            browser.contentView.addSubview(
              overlay, positioned: .below, relativeTo: browser.newTabHost)
          }
          self.imageView = overlay
          completion(true)
        }
      }
    }
  }

  /// 一時合成したスナップショット面を除去し、進行中の撮影完了を無効化する。
  func clear() {
    generation &+= 1
    imageView?.removeFromSuperview()
    imageView = nil
  }
}
