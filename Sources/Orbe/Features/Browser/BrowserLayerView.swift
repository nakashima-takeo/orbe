import AppKit
import QuartzCore
import SwiftUI
import WebKit

/// ウィンドウ最上層（Z=2）の内蔵ブラウザ AppKit 器。
/// 既存の `model.content`（Z=0 端末・ボード / Z=1 エディター）の上に兄弟配置され、
/// 開閉・幅変更・全面切替のいずれでも端末寸法へ一切干渉しない。
///
/// 不透明地は `barGround`（36pt ツールバー部）・`belowGround`（バーより下）・`sidebarGround`（サイドバー部）へ分離し、
/// `sheetView` 自身は背景色を持たず左落ち影だけを担う（全面 `⌥` めくりで `belowBar.alphaValue = 0` にした際、
/// 不透明な 36pt バーだけを残して下層を露出させるため）。
/// アクティブタブ 1 枚の `BrowserTabRuntime` のみを弱参照でマウントし、強参照所有は `BrowserSession` に一本化する。
final class BrowserLayerView: NSView {
  let session: BrowserSession
  let toolbar = BrowserToolbarModel()
  let snapBadge = BrowserSnapBadgeModel()
  let newTabModel = BrowserNewTabModel()
  let newTabActions = BrowserNewTabActions()
  let handoffCardModel = BrowserHandoffCardModel()
  let handoffActions = BrowserHandoffCardActions()
  let sidebarActions = BrowserSidebarActions()
  let popoverModel = BrowserPopoverModel()
  let findController = BrowserFindController()
  let findBarActions = BrowserFindBarActions()
  let consoleModel = BrowserConsoleDrawerModel()
  let consoleActions = BrowserConsoleDrawerActions()
  let dialogModel = BrowserJSDialogOverlayModel()
  let toastModel = BrowserToastModel()

  let leftVeilView = BrowserPassthroughView()
  let sheetView = BrowserSheetContainerView()
  let leftBorderLine = NSView()
  let barGround = NSView()
  let barHost: BrowserBarHost
  let belowBar = BrowserFlippedView()
  let belowGround = NSView()
  let contentStage = BrowserFlippedView()
  let findBarHost: BrowserFindBarHost
  let contentView = BrowserFlippedView()
  let consoleDrawerHost: BrowserConsoleDrawerHost
  let newTabHost: BrowserNewTabHost
  let handoffHost: BrowserHandoffCardHost
  let sidebarScrim = BrowserSidebarScrimView()
  let sidebarContainer = BrowserFlippedView()
  let sidebarGround = NSView()
  let sidebarHost: BrowserSidebarHost
  let sidebarBorder = NSView()
  let popoverHost: BrowserPopoverHost
  let jsDialogHost: BrowserJSDialogHost
  let toastHost: BrowserToastHost
  let resizeHandle = BrowserResizeHandleView()
  let snapBadgeHost: BrowserSnapBadgeHost
  let peekRailView = BrowserPassthroughView()

  /// `visual-check` 撮影中のみ `contentView` へ一時配置する `WKWebView.takeSnapshot` 合成面。
  var snapshotOverlay: NSImageView?

  /// 現在マウント中のアクティブタブ実行体（弱参照。強参照は `session.runtimes` が所有）。
  weak var mountedRuntime: BrowserTabRuntime?
  var displayedSpaceId: UUID?
  var displayedTabId: UUID?
  var webView: WKWebView? { mountedRuntime?.webView }
  var hasNavigated: Bool { mountedRuntime?.hasNavigated ?? false }
  var committedURL: URL? { mountedRuntime?.committedURL }
  var lastRequestedURL: URL? { mountedRuntime?.lastRequestedURL }
  var isProvisionalNavigation: Bool { mountedRuntime?.isProvisionalNavigation ?? false }

  var mode: BrowserMode = .closed
  var isPeeking = false
  var sheetRatio: CGFloat

  /// 右シート（既定: 閉）と全面（既定: 開）で独立に記憶するサイドバー開閉状態（メモリ保持のみ）。
  var sheetSidebarOpen = false
  var fullSidebarOpen = true
  var lastLayoutWasSidebarOverlay = false

  /// 窓の key 状態とブラウザ内焦点から上位（`WindowController`）が与える真のブラウザ焦点状態。
  var isBrowserFocused = false
  var isSheetHovered = false
  var resizeSession: BrowserResizeSession?

  enum Fade: Equatable {
    case sheet(closingWidth: CGFloat? = nil, closingSidebarOpen: Bool = false)
    case belowBar
  }
  var fade: Fade?
  var isFading: Bool { fade != nil }
  var fadeGeneration = 0
  var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

  let localization: LocalizationStore

  /// ブラウザ層から上位への操作通知（一方向クロージャ）。
  var onWindowCommand: ((WindowCommand) -> Void)?
  var onRequestModeChange: ((BrowserMode, Bool) -> Void)?
  var onNavigationFinish: (() -> Void)?
  var onAppleHandoffContextChange: (() -> Void)?
  /// ウィンドウ前面にパレット等のホストオーバーレイが出ているかを問い合わせる。
  var isHostOverlayPresented: (() -> Bool)?

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  init(
    session: BrowserSession? = nil,
    localization: LocalizationStore,
    fontResolver: ChromeFontResolver
  ) {
    let resolvedSession = session ?? BrowserSession.inMemory(language: localization.language)
    self.session = resolvedSession
    self.sheetRatio = CGFloat(resolvedSession.store.sheetRatio)
    self.localization = localization
    barHost = BrowserBarHost(
      rootView: BrowserBarRoot(model: toolbar, localization: localization))
    findBarHost = BrowserFindBarHost(
      rootView: BrowserFindBarView(
        controller: findController, localization: localization, actions: findBarActions))
    consoleDrawerHost = BrowserConsoleDrawerHost(
      rootView: BrowserConsoleDrawerView(
        model: consoleModel, store: resolvedSession.store, localization: localization,
        actions: consoleActions))
    newTabHost = BrowserNewTabHost(
      rootView: BrowserNewTabView(
        model: newTabModel, session: resolvedSession, localization: localization,
        fontResolver: fontResolver, actions: newTabActions))
    handoffHost = BrowserHandoffCardHost(
      rootView: BrowserHandoffCardView(
        model: handoffCardModel, session: resolvedSession, localization: localization,
        actions: handoffActions))
    sidebarHost = BrowserSidebarHost(
      rootView: BrowserSidebarRoot(
        store: resolvedSession.store, downloadManager: resolvedSession.downloadManager,
        localization: localization, fontResolver: fontResolver, actions: sidebarActions))
    popoverHost = BrowserPopoverHost(
      rootView: BrowserPopoverOverlayRoot(
        model: popoverModel, session: resolvedSession, localization: localization,
        fontResolver: fontResolver))
    jsDialogHost = BrowserJSDialogHost(
      rootView: BrowserJSDialogOverlay(model: dialogModel, localization: localization))
    toastHost = BrowserToastHost(rootView: BrowserToastView(model: toastModel))
    snapBadgeHost = BrowserSnapBadgeHost(
      rootView: BrowserSnapBadge(model: snapBadge, localization: localization))
    super.init(frame: .zero)
    wantsLayer = true
    clipsToBounds = true
    assembleViews()
    wireCallbacks()
    wireSidebarAndPopoverCallbacks()
    wireToolCallbacks()
    wireHandoffCardCallbacks()
    wireFindConsoleDialogCallbacks()
    wireSession()
    observeLocalization()
    mountRuntime(resolvedSession.activeRuntime)
    applyPresentation()
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(accessibilityDisplayOptionsDidChange),
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
  }
  required init?(coder: NSCoder) { fatalError("not supported") }

  deinit {
    NSWorkspace.shared.notificationCenter.removeObserver(self)
  }

  @objc private func accessibilityDisplayOptionsDidChange() {
    reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  }
}
