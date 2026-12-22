import AppKit

/// 確認ドック（選択域と「その他」自由入力欄）への着地および 0→1 自動着地の第 2 ガード解決。
extension HarnessFocusCoordinator {
  enum PendingAutoDockResult {
    case notPending
    case aborted
    case waitingMount
    case land(HarnessInquiryFocusView)
  }

  func focusInquiryDock(in hostView: HarnessTabHostView?) {
    preferInquiryDock(otherInput: false)
    applyFocusIfOwned(dockFocusView, in: hostView)
  }

  func focusDockOther(in hostView: HarnessTabHostView?) {
    preferInquiryDock(otherInput: true)
    applyFocusIfOwned(dockOtherTextView, in: hostView)
  }

  /// 0→1 自動着地要求を着地直前に再検査する単一解決関数。
  /// 条件を満たしドックがマウント済みなら `preferredRegion = .inquiryDock` を確定して返す。
  func resolvePendingAutoDockLanding(context: FocusResolutionContext) -> PendingAutoDockResult {
    guard pendingAutoDockLanding else { return .notPending }
    let canLand =
      context.hasActiveInquiry
      && !context.showsComposerInput
      && context.isComposerDraftEmpty
      && !context.isComposerComposing
      && !context.hasActiveHarnessTextSelection
    guard canLand else {
      clearPendingAutoDockLanding()
      return .aborted
    }
    guard let dock = dockFocusView, dock.window != nil else {
      return .waitingMount
    }
    preferInquiryDock(otherInput: false)
    return .land(dock)
  }

  /// 遅延マウントした確認ドックへ待機中の自動着地要求または明示着地要求を反映する。
  func applyPendingDockFocusIfOwned(
    in hostView: HarnessTabHostView?,
    context: FocusResolutionContext
  ) {
    guard let hostView, hostView.ownsKeyRouting else { return }
    switch resolvePendingAutoDockLanding(context: context) {
    case .land(let dock):
      applyFocusIfOwned(dock, in: hostView)
      return
    case .aborted, .waitingMount:
      return
    case .notPending:
      break
    }
    guard context.hasActiveInquiry, preferredRegion == .inquiryDock else { return }
    if prefersOtherInput, !context.isOtherInputAvailable {
      prefersOtherInput = false
    }
    guard let target = resolveDockFocusTarget(isOtherInputAvailable: context.isOtherInputAvailable)
    else {
      return
    }
    applyFocusIfOwned(target, in: hostView)
  }

  /// 遅延マウントした「その他（自由入力）」欄へ待機中の着地要求を反映する。
  func applyPendingDockOtherFocusIfOwned(
    in hostView: HarnessTabHostView?,
    hasActiveInquiry: Bool,
    isOtherInputAvailable: Bool
  ) {
    guard hasActiveInquiry, preferredRegion == .inquiryDock,
      prefersOtherInput, isOtherInputAvailable,
      let other = dockOtherTextView, other.window != nil
    else { return }
    applyFocusIfOwned(other, in: hostView)
  }

  /// 公開 AppKit API で `responder` 上に非空のテキスト選択が存在するか判定する。
  /// SwiftUI `.textSelection(.enabled)`（`AppKitTextInteractionView`）は `NSTextView` 非準拠かつ
  /// 選択解除後も空選択のまま `firstResponder` に残留し得るため、`NSAccessibility` の選択範囲長で判別する。
  static func hasActiveTextSelection(_ responder: NSResponder?) -> Bool {
    if let textView = responder as? NSTextView {
      return textView.selectedRanges.contains { $0.rangeValue.length > 0 }
    }
    if let view = responder as? NSView {
      if let ranges = view.accessibilitySelectedTextRanges(),
        ranges.contains(where: { $0.rangeValue.length > 0 })
      {
        return true
      }
      return view.accessibilitySelectedTextRange().length > 0
    }
    return false
  }

  /// ハーネス面内に非空のテキスト選択が存在するか判定する（面外の改名欄・ポップオーバー・エディター等の選択を除外する）。
  static func hasActiveHarnessTextSelection(in hostView: HarnessTabHostView?) -> Bool {
    guard let hostView, hostView.focusIsInside else { return false }
    return hasActiveTextSelection(hostView.window?.firstResponder)
  }

  /// イベント起点のテキスト選択判定（ウィンドウ不在の単体テスト経路では登録済み入力欄へフォールバックする）。
  func hasActiveTextSelection(
    for event: NSEvent?,
    responderKind: ResponderKind,
    in hostView: HarnessTabHostView?
  ) -> Bool {
    if let window = event?.window ?? hostView?.window {
      return Self.hasActiveTextSelection(window.firstResponder)
    }
    switch responderKind {
    case .composer:
      return Self.hasActiveTextSelection(composerTextView)
    case .dockOther:
      return Self.hasActiveTextSelection(dockOtherTextView)
    case .search:
      return Self.hasActiveTextSelection(searchTextView)
    case .dock, .host, .other:
      return false
    }
  }

  /// `HarnessTabHostView.focusTarget` から呼ばれる焦点先解決。
  /// 開いた検索欄への着地待ちを最優先し、未確定の 0→1 自動着地要求があるときは第 2 ガードを通して判定し、通常時は
  /// 優先域・最小入力欄・確認カード単体（非選択時）の順に解決する。
  func resolveFocusTarget(context: FocusResolutionContext) -> NSResponder? {
    if pendingSearchFocus, let field = searchTextView, field.window != nil {
      return field
    }
    switch resolvePendingAutoDockLanding(context: context) {
    case .land(let dock):
      return dock
    case .waitingMount:
      return nil
    case .aborted, .notPending:
      break
    }
    if context.hasActiveInquiry, preferredRegion == .inquiryDock {
      return resolveDockFocusTarget(isOtherInputAvailable: context.isOtherInputAvailable)
    }
    if context.canCompose, context.showsComposerInput,
      let composer = composerTextView, composer.window != nil
    {
      return prepareComposerForFocus(composer)
    }
    if context.hasActiveInquiry, !context.showsComposerInput,
      !context.hasActiveHarnessTextSelection,
      let dock = dockFocusView, dock.window != nil
    {
      return dock
    }
    return nil
  }

  /// 入力可能になったとき（ドラフト表示・初回失敗・接続完了）の着地。ホスト自身が焦点を握る場合のみ移す。
  func applyComposeLandingIfOwned(
    in hostView: HarnessTabHostView?,
    context: FocusResolutionContext
  ) {
    guard context.canCompose, let hostView, hostView.ownsKeyRouting,
      let window = hostView.window, window.firstResponder === hostView
    else { return }
    guard let target = resolveFocusTarget(context: context) else { return }
    window.makeFirstResponder(target)
  }
}
