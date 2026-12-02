import Foundation

/// ブラウザクローム内の AppKit テキスト入力欄 4 種。
enum BrowserChromeTextInputKind: Equatable, Sendable {
  case toolbarURL
  case newTab
  case find
  case consoleEval
}

/// ビュー内ユーティリティポップオーバー 2 種（フォーム系ポップオーバーとはキー保護規則を分離）。
enum BrowserUtilityPopoverKind: Equatable, Sendable {
  case moreMenu
  case downloads
}

/// ブラウザ層（Z=2）の最前面対話文脈を表す単一優先度モデル。
/// 優先順: `.jsDialog` > `.formPopover` > `.utilityPopover` > `.sidebarOverlay` > `.chromeTextInput`
/// > `.handoffCard` > `.page`。
/// 焦点先・`Tab` 循環境界・JS ダイアログ提示可否・キー裁定・`Esc` 解除順をすべてここから網羅導出する。
enum BrowserInteractionContext: Equatable, Sendable {
  /// アクティブタブのページ・URL 利用可能性（ページ必須・URL 必須ショートカットの成立判定に使う）。
  enum PageAvailability: Equatable, Sendable {
    /// 実 Web ページが表示中（ページ必須・URL 必須ともに有効）。
    case livePage
    /// 実ページは無いが有効な HTTP(S) URL を保持中（外部転送案内カード等）。
    case urlOnly
    /// 実ページも有効 URL も不在（未遷移タブ等）。
    case none

    func supports(_ action: BrowserKeyAction) -> Bool {
      switch self {
      case .livePage:
        true
      case .urlOnly:
        !BrowserInteractionContext.requiresLiveWebPage(action)
      case .none:
        !BrowserInteractionContext.requiresLiveWebPage(action)
          && !BrowserInteractionContext.requiresActiveURL(action)
      }
    }
  }

  case jsDialog
  case formPopover
  case utilityPopover(BrowserUtilityPopoverKind, pageAvailability: PageAvailability = .livePage)
  case sidebarOverlay(editingToolbarURL: Bool, pageAvailability: PageAvailability = .livePage)
  case chromeTextInput(BrowserChromeTextInputKind, pageAvailability: PageAvailability = .livePage)
  case handoffCard
  case page

  enum FocusTargetKind: Equatable, Sendable {
    case jsDialog
    case selfLayer
    case webView
  }

  enum ContainmentBoundaryKind: Equatable, Sendable {
    case jsDialog
    case popover
    case toolbar
    case sidebar
    case newTab
    case findBar
    case consoleDrawer
    case webView
    case selfLayer
  }

  enum BrowserActionDisposition: Equatable, Sendable {
    case execute
    case keepPopoverAndExecute
    case closePopoverAndExecute
    case toggleClosePopover
    case consume
  }

  enum WindowCommandDisposition: Equatable, Sendable {
    case forward
    case closePopoverAndForward
    case endURLEditingAndForward
    case passthroughToTextEditor
    case consume
  }

  struct Snapshot: Equatable {
    var hasActiveJSDialog = false
    var popoverState: BrowserPopoverState?
    var isSidebarOverlay = false
    var isEditingToolbarURL = false
    var isEditingFind = false
    var isEditingConsoleEval = false
    var isEditingNewTabURL = false
    var isShowingHandoffCard = false
    var pageAvailability: PageAvailability = .livePage
  }

  static func resolve(_ snapshot: Snapshot) -> BrowserInteractionContext {
    let availability: PageAvailability =
      snapshot.isShowingHandoffCard
      ? (snapshot.pageAvailability == .none ? .none : .urlOnly)
      : snapshot.pageAvailability
    if snapshot.hasActiveJSDialog { return .jsDialog }
    if let popoverState = snapshot.popoverState {
      switch popoverState {
      case .profile, .createSpace, .editSpace:
        return .formPopover
      case .moreMenu:
        return .utilityPopover(.moreMenu, pageAvailability: availability)
      case .downloads:
        return .utilityPopover(.downloads, pageAvailability: availability)
      }
    }
    if snapshot.isSidebarOverlay {
      return .sidebarOverlay(
        editingToolbarURL: snapshot.isEditingToolbarURL,
        pageAvailability: availability)
    }
    if snapshot.isEditingToolbarURL {
      return .chromeTextInput(.toolbarURL, pageAvailability: availability)
    }
    if snapshot.isEditingFind {
      return .chromeTextInput(.find, pageAvailability: availability)
    }
    if snapshot.isEditingConsoleEval {
      return .chromeTextInput(.consoleEval, pageAvailability: availability)
    }
    if snapshot.isEditingNewTabURL {
      return .chromeTextInput(.newTab, pageAvailability: availability)
    }
    if snapshot.isShowingHandoffCard { return .handoffCard }
    return .page
  }

  /// 新規 JS ダイアログの提示（または提示中キューへの積み増し）を許可するか。
  /// 既存ダイアログを除いた下層対話文脈が `.page` のときのみ許可する。
  static func allowsJSDialogPresentation(in snapshot: Snapshot) -> Bool {
    var underlying = snapshot
    underlying.hasActiveJSDialog = false
    return resolve(underlying) == .page
  }

  /// 上位の対話文脈に遮られておらず、本文ステージ（WebView・新タブ・案内カード）へ焦点を移せる状態か。
  var allowsContentStageFocus: Bool {
    switch self {
    case .page, .handoffCard:
      true
    case .jsDialog, .formPopover, .utilityPopover, .sidebarOverlay, .chromeTextInput:
      false
    }
  }

  /// 指定したクローム入力欄へ非同期フォーカスを当ててよい対話文脈か。
  func allowsChromeInputFocus(_ input: BrowserChromeTextInputKind) -> Bool {
    switch self {
    case .page, .handoffCard:
      true
    case .chromeTextInput(let active, _):
      active == input
    case .sidebarOverlay(let editingToolbarURL, _):
      input == .toolbarURL && editingToolbarURL
    case .jsDialog, .formPopover, .utilityPopover:
      false
    }
  }

  func focusTarget(hasNavigatedWebView: Bool) -> FocusTargetKind {
    switch self {
    case .jsDialog:
      return .jsDialog
    case .formPopover, .utilityPopover, .sidebarOverlay, .handoffCard:
      return .selfLayer
    case .chromeTextInput(_, let availability):
      return (availability == .livePage && hasNavigatedWebView) ? .webView : .selfLayer
    case .page:
      return hasNavigatedWebView ? .webView : .selfLayer
    }
  }

  func containmentBoundary(hasNavigatedWebView: Bool) -> ContainmentBoundaryKind {
    switch self {
    case .jsDialog:
      return .jsDialog
    case .formPopover, .utilityPopover:
      return .popover
    case .sidebarOverlay(let editingToolbarURL, _):
      return editingToolbarURL ? .toolbar : .sidebar
    case .chromeTextInput(let kind, _):
      switch kind {
      case .toolbarURL: return .toolbar
      case .newTab: return .newTab
      case .find: return .findBar
      case .consoleEval: return .consoleDrawer
      }
    case .handoffCard:
      return .selfLayer
    case .page:
      return hasNavigatedWebView ? .webView : .selfLayer
    }
  }

  func disposition(for action: BrowserKeyAction) -> BrowserActionDisposition {
    switch self {
    case .jsDialog, .formPopover:
      return .consume
    case .utilityPopover(.moreMenu, let availability):
      if !availability.supports(action) {
        return .consume
      }
      switch action {
      case .zoomIn, .zoomOut, .resetZoom:
        return .keepPopoverAndExecute
      default:
        return .closePopoverAndExecute
      }
    case .utilityPopover(.downloads, let availability):
      if action == .toggleDownloads {
        return .toggleClosePopover
      }
      if !availability.supports(action) {
        return .consume
      }
      return .closePopoverAndExecute
    case .sidebarOverlay(let editingToolbarURL, let availability):
      if !availability.supports(action) {
        return .consume
      }
      if editingToolbarURL {
        return textInputDisposition(for: action, input: .toolbarURL)
      }
      return .execute
    case .chromeTextInput(let input, let availability):
      if !availability.supports(action) {
        return .consume
      }
      return textInputDisposition(for: action, input: input)
    case .handoffCard:
      return PageAvailability.urlOnly.supports(action) ? .execute : .consume
    case .page:
      return .execute
    }
  }

  func disposition(
    for command: WindowCommand, isArrowTabSwitch: Bool, isTextEditorInModal: Bool
  ) -> WindowCommandDisposition {
    switch self {
    case .jsDialog, .formPopover:
      if isArrowTabSwitch && isTextEditorInModal {
        return .passthroughToTextEditor
      }
      return .consume
    case .utilityPopover:
      return .closePopoverAndForward
    case .sidebarOverlay(let editingToolbarURL, _):
      if editingToolbarURL {
        return isArrowTabSwitch ? .passthroughToTextEditor : .endURLEditingAndForward
      }
      return .forward
    case .chromeTextInput(let kind, _):
      if isArrowTabSwitch {
        return .passthroughToTextEditor
      }
      return kind == .toolbarURL ? .endURLEditingAndForward : .forward
    case .handoffCard, .page:
      return .forward
    }
  }

  private static func requiresLiveWebPage(_ action: BrowserKeyAction) -> Bool {
    switch action {
    case .zoomIn, .zoomOut, .resetZoom, .find, .printPage, .reload:
      true
    case .newTab, .closeTab, .reopenClosedTab, .toggleSidebar, .focusAddressBar,
      .copyCleanURL, .openExternal, .toggleDownloads, .toggleConsole:
      false
    }
  }

  private static func requiresActiveURL(_ action: BrowserKeyAction) -> Bool {
    switch action {
    case .copyCleanURL, .openExternal:
      true
    case .newTab, .closeTab, .reload, .reopenClosedTab, .toggleSidebar, .focusAddressBar, .find,
      .zoomIn, .zoomOut, .resetZoom, .printPage, .toggleDownloads, .toggleConsole:
      false
    }
  }

  private func textInputDisposition(
    for action: BrowserKeyAction, input: BrowserChromeTextInputKind
  ) -> BrowserActionDisposition {
    switch action {
    case .focusAddressBar, .find, .toggleDownloads, .toggleConsole,
      .toggleSidebar, .newTab, .closeTab, .reopenClosedTab:
      return .execute
    case .zoomIn, .zoomOut, .resetZoom:
      return (input == .find || input == .consoleEval) ? .execute : .consume
    case .reload, .printPage, .copyCleanURL, .openExternal:
      return .consume
    }
  }
}
