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
/// 優先順: `.jsDialog` > `.formPopover` > `.utilityPopover` > `.sidebarOverlay` > `.chromeTextInput` > `.page`。
/// 焦点先・`Tab` 循環境界・JS ダイアログ提示可否・キー裁定・`Esc` 解除順をすべてここから網羅導出する。
enum BrowserInteractionContext: Equatable, Sendable {
  case jsDialog
  case formPopover
  case utilityPopover(BrowserUtilityPopoverKind)
  case sidebarOverlay(editingToolbarURL: Bool)
  case chromeTextInput(BrowserChromeTextInputKind)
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
  }

  static func resolve(_ snapshot: Snapshot) -> BrowserInteractionContext {
    if snapshot.hasActiveJSDialog { return .jsDialog }
    if let popoverState = snapshot.popoverState {
      switch popoverState {
      case .profile, .createSpace, .editSpace:
        return .formPopover
      case .moreMenu:
        return .utilityPopover(.moreMenu)
      case .downloads:
        return .utilityPopover(.downloads)
      }
    }
    if snapshot.isSidebarOverlay {
      return .sidebarOverlay(editingToolbarURL: snapshot.isEditingToolbarURL)
    }
    if snapshot.isEditingToolbarURL { return .chromeTextInput(.toolbarURL) }
    if snapshot.isEditingFind { return .chromeTextInput(.find) }
    if snapshot.isEditingConsoleEval { return .chromeTextInput(.consoleEval) }
    if snapshot.isEditingNewTabURL { return .chromeTextInput(.newTab) }
    return .page
  }

  var allowsJSDialogPresentation: Bool {
    self == .page || self == .jsDialog
  }

  func focusTarget(hasNavigatedWebView: Bool) -> FocusTargetKind {
    switch self {
    case .jsDialog:
      return .jsDialog
    case .formPopover, .utilityPopover, .sidebarOverlay:
      return .selfLayer
    case .chromeTextInput, .page:
      return hasNavigatedWebView ? .webView : .selfLayer
    }
  }

  func containmentBoundary(hasNavigatedWebView: Bool) -> ContainmentBoundaryKind {
    switch self {
    case .jsDialog:
      return .jsDialog
    case .formPopover, .utilityPopover:
      return .popover
    case .sidebarOverlay(let editingToolbarURL):
      return editingToolbarURL ? .toolbar : .sidebar
    case .chromeTextInput(let kind):
      switch kind {
      case .toolbarURL: return .toolbar
      case .newTab: return .newTab
      case .find: return .findBar
      case .consoleEval: return .consoleDrawer
      }
    case .page:
      return hasNavigatedWebView ? .webView : .selfLayer
    }
  }

  func disposition(for action: BrowserKeyAction) -> BrowserActionDisposition {
    switch self {
    case .jsDialog, .formPopover:
      return .consume
    case .utilityPopover(.moreMenu):
      switch action {
      case .zoomIn, .zoomOut, .resetZoom:
        return .keepPopoverAndExecute
      default:
        return .closePopoverAndExecute
      }
    case .utilityPopover(.downloads):
      if action == .toggleDownloads {
        return .toggleClosePopover
      }
      return .closePopoverAndExecute
    case .sidebarOverlay(let editingToolbarURL):
      if editingToolbarURL {
        return textInputDisposition(for: action, input: .toolbarURL)
      }
      return .execute
    case .chromeTextInput(let input):
      return textInputDisposition(for: action, input: input)
    case .page:
      return .execute
    }
  }

  func disposition(
    for command: WindowCommand, isArrowTabSwitch: Bool, isTextEditorInPopover: Bool
  ) -> WindowCommandDisposition {
    switch self {
    case .jsDialog:
      return .consume
    case .formPopover:
      if isArrowTabSwitch && isTextEditorInPopover {
        return .passthroughToTextEditor
      }
      return .consume
    case .utilityPopover:
      return .closePopoverAndForward
    case .sidebarOverlay(let editingToolbarURL):
      if editingToolbarURL {
        return isArrowTabSwitch ? .passthroughToTextEditor : .consume
      }
      return .forward
    case .chromeTextInput:
      return isArrowTabSwitch ? .passthroughToTextEditor : .consume
    case .page:
      return .forward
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
