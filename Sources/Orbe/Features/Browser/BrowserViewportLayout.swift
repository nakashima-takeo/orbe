import Foundation

/// Console ドロワーの配置方向（本文領域幅 680pt を境界に切替）。
enum BrowserConsolePlacement: Equatable, Sendable {
  case right
  case bottom
}

/// `contentStage` 内部の 3 兄弟（Find バー・本文専用 `contentView`・Console ドロワー）の純粋幾何計算。
/// 3 領域は互いに重ならず、`contentView` が `webView`・`newTabHost`・撮影時 `snapshotOverlay` のみを保持する契約を守る。
struct BrowserViewportLayout: Equatable, Sendable {
  let findBarFrame: NSRect
  let webFrame: NSRect
  let consoleFrame: NSRect
  let consolePlacement: BrowserConsolePlacement?

  static func compute(
    stageBounds: NSRect, isFindOpen: Bool, isConsoleOpen: Bool
  ) -> BrowserViewportLayout {
    let stageW = max(0, stageBounds.width)
    let stageH = max(0, stageBounds.height)
    let findH = isFindOpen ? min(Theme.Layout.browserFindBarHeight, stageH) : 0
    let findBarFrame =
      isFindOpen ? NSRect(x: 0, y: 0, width: stageW, height: findH) : .zero
    let bodyY = findH
    let bodyH = max(0, stageH - findH)
    let bodyRect = NSRect(x: 0, y: bodyY, width: stageW, height: bodyH)

    guard isConsoleOpen, stageW > 0, bodyH > 0 else {
      return BrowserViewportLayout(
        findBarFrame: findBarFrame, webFrame: bodyRect,
        consoleFrame: .zero, consolePlacement: nil)
    }

    if bodyRect.width >= Theme.Layout.browserConsoleWideThreshold {
      let drawerW = min(Theme.Layout.browserConsoleRightWidth, bodyRect.width)
      let webW = max(0, bodyRect.width - drawerW)
      return BrowserViewportLayout(
        findBarFrame: findBarFrame,
        webFrame: NSRect(x: 0, y: bodyY, width: webW, height: bodyH),
        consoleFrame: NSRect(x: webW, y: bodyY, width: drawerW, height: bodyH),
        consolePlacement: .right)
    }

    let preferred = max(
      Theme.Layout.browserConsoleBottomMinHeight, floor(bodyH * 0.4))
    let upperBound = min(
      Theme.Layout.browserConsoleBottomMaxHeight, floor(bodyH * 0.6))
    let drawerH = min(bodyH, min(preferred, upperBound))
    let webH = max(0, bodyH - drawerH)
    return BrowserViewportLayout(
      findBarFrame: findBarFrame,
      webFrame: NSRect(x: 0, y: bodyY, width: stageW, height: webH),
      consoleFrame: NSRect(x: 0, y: bodyY + webH, width: stageW, height: drawerH),
      consolePlacement: .bottom)
  }
}
