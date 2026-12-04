import Foundation

/// 36px ブラウザツールバーの観測モデル。`BrowserLayerView` が書き、SwiftUI `BrowserBarRoot` が読む。
@Observable final class BrowserToolbarModel {
  var mode: BrowserMode = .closed
  var isSidebarOpen = false
  var displayURL: BrowserDisplayURL?
  var rawURL: String { displayURL?.raw ?? "" }
  var canGoBack = false
  var canGoForward = false
  var canReloadOrStop = false
  var isLoading = false
  var estimatedProgress = 0.0
  /// ツールバー子要素を通常濃度（1.0）で描くか。false のとき子要素だけ 0.68 へ落ち着かせる。
  var isInteractiveFocused = true
  var isPeeking = false
  var peekUnderlay: BrowserPeekUnderlay = .terminal
  var isEditingURL = false
  var editingText = ""
  /// 上限超過 URL の編集開始時に保持する省略後文字列と元 URL の組。編集変更・終了時に破棄する。
  @ObservationIgnored var truncatedEditOriginal: (truncatedText: String, fullRawURL: String)?
  /// インライン URL 編集の開始ごとに進めるトークン。入力欄のフォーカス＋全選択を 1 回だけ起動する。
  var editSessionToken = 0
  var isConsoleOpen = false
  var consoleErrorCount = 0
  var isMoreMenuOpen = false

  @ObservationIgnored var onToggleSidebar: () -> Void = {}
  @ObservationIgnored var onBack: () -> Void = {}
  @ObservationIgnored var onForward: () -> Void = {}
  @ObservationIgnored var onReloadOrStop: () -> Void = {}
  @ObservationIgnored var onToggleConsole: () -> Void = {}
  @ObservationIgnored var onToggleFull: () -> Void = {}
  @ObservationIgnored var onToggleMoreMenu: () -> Void = {}
  @ObservationIgnored var canFocusURL: () -> Bool = { true }
  @ObservationIgnored var onBeginURLEditing: () -> Void = {}
  /// 確定入力を受け、URL 遷移または Google 検索として受理・遷移できたなら true（編集終了）、不可なら false（編集継続）。
  @ObservationIgnored var onCommitURL: (String) -> Bool = { _ in false }
  @ObservationIgnored var onCancelURL: () -> Void = {}
  @ObservationIgnored var onBlurURL: () -> Void = {}
}

/// リサイズ中のスナップ表示モデル。ドラッグしていない間は `kind == nil`。
@Observable final class BrowserSnapBadgeModel {
  var kind: BrowserResizeSession.SnapBadgeKind?
}
