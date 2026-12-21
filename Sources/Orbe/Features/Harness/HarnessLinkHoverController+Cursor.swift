import AppKit

/// ハーネス面リンクホバーのカーソル保護（`HarnessHostingView.cursorUpdate` / `layout` および
/// `CA::Transaction` コミット直後の RunLoop オブザーバーによる指カーソル再確定・既定カーソル復帰）。
extension HarnessLinkHoverController {
  /// `HarnessHostingView.cursorUpdate(with:)` から呼ばれ、リンクホバー中なら指カーソルを確定して `true` を返す。
  /// 非ホバー時は `false` を返して `super.cursorUpdate(with:)`（通常テキストの I ビーム・余白の矢印）へ委譲する。
  func handleHostingCursorUpdate() -> Bool {
    guard let hostView, let window = hostView.window else { return false }
    let windowPoint = currentWindowMouseLocation(window)
    handlePointerMove(at: windowPoint, duringPointerEvent: true)
    if isHoveringLink {
      needsCursorRestoreIfPointingHand = false
      NSCursor.pointingHand.set()
      return true
    }
    needsCursorRestoreIfPointingHand = false
    return false
  }

  /// `HarnessHostingView.layout()` および `CA::Transaction` コミット直後の RunLoop オブザーバーから呼ばれ、
  /// SwiftUI の描画後アクションが上書きしたカーソルをリンクホバー中の指カーソルへ即時再適用する。
  func reapplyCursorAfterHostingUpdate() {
    guard isHoveringLink, let hostView, let window = hostView.window,
      window.isKeyWindow, !hostView.isHiddenOrHasHiddenAncestor
    else { return }
    let hostPoint = hostView.convert(currentWindowMouseLocation(window), from: nil)
    guard hostView.bounds.contains(hostPoint) else { return }
    if NSCursor.current !== NSCursor.pointingHand {
      NSCursor.pointingHand.set()
    }
  }

  func installPostCommitCursorObserverIfNeeded() {
    guard postCommitCursorObserver == nil else { return }
    let observer = CFRunLoopObserverCreateWithHandler(
      kCFAllocatorDefault,
      CFRunLoopActivity.beforeWaiting.rawValue,
      true,
      2_000_001
    ) { [weak self] _, _ in
      MainActor.assumeIsolated {
        self?.reapplyCursorAfterHostingUpdate()
      }
    }
    guard let observer else { return }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    postCommitCursorObserver = observer
  }

  func removePostCommitCursorObserver() {
    guard let observer = postCommitCursorObserver else { return }
    CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
    postCommitCursorObserver = nil
  }

  func restoreDefaultCursor(at windowPoint: NSPoint? = nil) {
    guard let hostView, let window = hostView.window, window.isKeyWindow else { return }
    guard NSCursor.current === NSCursor.pointingHand else { return }
    let targetView = window.contentView ?? hostView
    let resolvedPoint = windowPoint ?? currentWindowMouseLocation(window)
    let point = targetView.convert(resolvedPoint, from: nil)
    guard targetView.bounds.contains(point) else { return }
    NSCursor.arrow.set()
    window.invalidateCursorRects(for: targetView)
  }
}
