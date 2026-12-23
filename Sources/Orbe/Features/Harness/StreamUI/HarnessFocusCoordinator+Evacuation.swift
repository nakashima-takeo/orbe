import AppKit
import SwiftUI

/// 領域所在判定専用の透明・非イベント介入アンカー。
final class HarnessFocusRegionAnchorView: NSView {
  override var acceptsFirstResponder: Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 各画面領域の背景へ配置し、`HarnessFocusCoordinator` へ座標アンカーを登録する軽量ホスト。
struct HarnessFocusRegionAnchor: NSViewRepresentable {
  let region: HarnessFocusCoordinator.ContentRegion
  let focusCoordinator: HarnessFocusCoordinator

  func makeCoordinator() -> Coordinator {
    Coordinator(region: region, focusCoordinator: focusCoordinator)
  }

  func makeNSView(context: Context) -> HarnessFocusRegionAnchorView {
    let view = HarnessFocusRegionAnchorView(frame: .zero)
    focusCoordinator.registerRegionAnchor(view, for: region)
    return view
  }

  func updateNSView(_ nsView: HarnessFocusRegionAnchorView, context: Context) {
    if context.coordinator.region != region
      || context.coordinator.focusCoordinator !== focusCoordinator
    {
      context.coordinator.focusCoordinator?.unregisterRegionAnchor(
        nsView, for: context.coordinator.region)
      context.coordinator.region = region
      context.coordinator.focusCoordinator = focusCoordinator
      focusCoordinator.registerRegionAnchor(nsView, for: region)
    }
  }

  static func dismantleNSView(
    _ nsView: HarnessFocusRegionAnchorView,
    coordinator: Coordinator
  ) {
    coordinator.focusCoordinator?.unregisterRegionAnchor(nsView, for: coordinator.region)
  }

  final class Coordinator {
    var region: HarnessFocusCoordinator.ContentRegion
    weak var focusCoordinator: HarnessFocusCoordinator?

    init(
      region: HarnessFocusCoordinator.ContentRegion,
      focusCoordinator: HarnessFocusCoordinator
    ) {
      self.region = region
      self.focusCoordinator = focusCoordinator
    }
  }
}

/// 領域アンカーを用いた `.other` 所在判定と、除去契機別の同期フォーカス退避。
extension HarnessFocusCoordinator {
  /// `.other` レスポンダーが属する画面領域を返す。アンカー未配置・非表示・非交差時は `nil`。
  func otherResponderRegion(
    _ responder: NSResponder?,
    in hostView: HarnessTabHostView
  ) -> ContentRegion? {
    guard classifyResponder(responder, in: hostView) == .other,
      let view = responder as? NSView,
      view.window === hostView.window
    else { return nil }
    for region in ContentRegion.allCases {
      if let anchor = anchorView(for: region), view.isDescendant(of: anchor) {
        return region
      }
    }
    // macOS 14+ は clipsToBounds == false のビューで visibleRect が親側へ拡張されるため bounds と交差を取る。
    let clipped = view.bounds.intersection(view.visibleRect)
    let sampleBounds = (!clipped.isNull && !clipped.isEmpty) ? clipped : view.bounds
    let responderRect = view.convert(sampleBounds, to: hostView)
    guard !responderRect.isEmpty else { return nil }
    var bestRegion: ContentRegion?
    var bestArea: CGFloat = 0
    for region in ContentRegion.allCases {
      guard let anchor = anchorView(for: region),
        anchor.window === hostView.window,
        !anchor.isHiddenOrHasHiddenAncestor
      else { continue }
      let anchorRect = anchor.convert(anchor.bounds, to: hostView)
      guard !anchorRect.isEmpty else { continue }
      let intersection = anchorRect.intersection(responderRect)
      guard !intersection.isNull, !intersection.isEmpty else { continue }
      let area = intersection.width * intersection.height
      if area > bestArea {
        bestArea = area
        bestRegion = region
      }
    }
    return bestRegion
  }

  /// 問い合わせ全解消時、確認カード領域の焦点（または確認待ちでホストへ退避していた焦点）を入力欄へ戻す
  /// （ストリーム選択は壊さない）。入力欄が畳まれていて未マウントなら、ホストに留めて再マウント時に着地させる。
  func handleInquiriesEmptied(in hostView: HarnessTabHostView?, canCompose: Bool) {
    clearPendingAutoDockLanding()
    let wasInDock =
      preferredRegion == .inquiryDock || activeFocus == .dock || activeFocus == .dockOther
    if wasInDock {
      preferComposer()
    }
    guard canCompose, let hostView, hostView.ownsKeyRouting, let window = hostView.window else {
      return
    }
    let kind = classifyResponder(window.firstResponder, in: hostView)
    let needsEvacuation: Bool
    switch kind {
    case .dock, .dockOther:
      needsEvacuation = true
    case .other:
      needsEvacuation = shouldEvacuateOtherResponder(
        window.firstResponder, in: hostView, for: .dock)
    case .host:
      // 確認カードからの退避先、または 0→1 到着で入力欄から安全退避した先。どちらも入力欄へ戻す。
      needsEvacuation = true
    case .composer, .search:
      needsEvacuation = false
    }
    guard needsEvacuation else { return }
    if let composer = composerTextView, composer.window != nil {
      evacuateResponder(to: prepareComposerForFocus(composer), fallback: hostView, in: window)
    } else {
      markPendingComposerFocus()
      evacuateResponder(to: hostView, fallback: hostView, in: window)
    }
  }

  /// 問い合わせ 0→1 到着で入力欄を畳む前に、入力欄の焦点をホストへ同期退避してアンマウント中の `ownsKeyRouting` を保つ。
  func evacuateComposerToHostOnInquiryArrival(in hostView: HarnessTabHostView?) {
    guard let hostView, hostView.ownsKeyRouting, let window = hostView.window,
      classifyResponder(window.firstResponder, in: hostView) == .composer
    else { return }
    composerTextView?.confirmComposition()
    evacuateResponder(to: hostView, fallback: hostView, in: window)
  }

  /// 確認待ち中の空の最小入力欄を畳む前に、入力欄の焦点を遷移先（未マウントなら `dockFocusView ?? hostView`）へ
  /// 同期退避して `ownsKeyRouting` を保つ。
  func evacuateComposerForInquiryCollapse(
    movingToOther: Bool,
    in hostView: HarnessTabHostView?
  ) {
    preferInquiryDock(otherInput: movingToOther)
    guard let hostView, hostView.ownsKeyRouting, let window = hostView.window,
      classifyResponder(window.firstResponder, in: hostView) == .composer
    else { return }
    composerTextView?.confirmComposition()
    let primary: NSResponder? =
      movingToOther
      ? (dockOtherTextView?.window != nil ? dockOtherTextView : nil)
      : (dockFocusView?.window != nil ? dockFocusView : nil)
    let fallbackDock: NSResponder? = dockFocusView?.window != nil ? dockFocusView : nil
    evacuateResponder(to: primary ?? fallbackDock ?? hostView, fallback: hostView, in: window)
  }

  /// 問い合わせ交代または「その他」欄非表示時に、確認ドック内の焦点（`.dockOther` / ドック領域 `.other`）を
  /// ドック本体へ退避する。
  func handleInquirySubtreeChanged(in hostView: HarnessTabHostView?) {
    let isDockSubtreeFocus: Bool
    if let hostView, hostView.ownsKeyRouting, let window = hostView.window {
      let kind = classifyResponder(window.firstResponder, in: hostView)
      isDockSubtreeFocus =
        kind == .dockOther
        || shouldEvacuateOtherResponder(window.firstResponder, in: hostView, for: .dock)
    } else {
      isDockSubtreeFocus = false
    }
    guard activeFocus == .dockOther || isDockSubtreeFocus else {
      clearOtherInputPreference()
      return
    }
    preferInquiryDock(otherInput: false)
    guard let hostView, hostView.ownsKeyRouting, let window = hostView.window else { return }
    let target: NSResponder = (dockFocusView?.window != nil ? dockFocusView : nil) ?? hostView
    evacuateResponder(to: target, fallback: hostView, in: window)
  }

  /// セッション切替・ログ折りたたみ・表示列の差し替えで選択可能サブツリーが消滅するときに、ストリーム領域の `.other` を同期退避する。
  func evacuateOtherInStream(
    in hostView: HarnessTabHostView?,
    canCompose: Bool,
    hasActiveInquiry: Bool,
    showsComposerInput: Bool
  ) {
    guard let hostView, hostView.ownsKeyRouting, let window = hostView.window else { return }
    guard shouldEvacuateOtherResponder(window.firstResponder, in: hostView, for: .stream) else {
      return
    }
    let target = composeFocusTargetOrHost(
      in: hostView, canCompose: canCompose, hasActiveInquiry: hasActiveInquiry,
      showsComposerInput: showsComposerInput)
    evacuateResponder(to: target, fallback: hostView, in: window)
  }

  /// 許可ドックの `rawInput` 折りたたみ時に、確認ドック領域の `.other` をドック本体へ同期退避する。
  func evacuateOtherInDock(in hostView: HarnessTabHostView?) {
    guard let hostView, hostView.ownsKeyRouting, let window = hostView.window else { return }
    guard shouldEvacuateOtherResponder(window.firstResponder, in: hostView, for: .dock) else {
      return
    }
    preferInquiryDock(otherInput: false)
    let target: NSResponder = (dockFocusView?.window != nil ? dockFocusView : nil) ?? hostView
    evacuateResponder(to: target, fallback: hostView, in: window)
  }

  /// バナーが消えるときに、バナー領域の `.other` を同期退避する。
  func evacuateOtherInBanner(
    in hostView: HarnessTabHostView?,
    canCompose: Bool,
    hasActiveInquiry: Bool,
    showsComposerInput: Bool
  ) {
    guard let hostView, hostView.ownsKeyRouting, let window = hostView.window else { return }
    guard shouldEvacuateOtherResponder(window.firstResponder, in: hostView, for: .banner) else {
      return
    }
    let target = composeFocusTargetOrHost(
      in: hostView, canCompose: canCompose, hasActiveInquiry: hasActiveInquiry,
      showsComposerInput: showsComposerInput)
    evacuateResponder(to: target, fallback: hostView, in: window)
  }

  /// 状態パネルを離れるときに、状態パネル領域の `.other` を `hostView` へ同期退避する。
  func evacuateOtherInStatePanel(in hostView: HarnessTabHostView?) {
    guard let hostView, hostView.ownsKeyRouting, let window = hostView.window else { return }
    guard shouldEvacuateOtherResponder(window.firstResponder, in: hostView, for: .statePanel)
    else { return }
    evacuateResponder(to: hostView, fallback: hostView, in: window)
  }

  /// 入力できなくなったときに、`hostView` と検索欄以外の任意焦点を同期的に `hostView` へ退避する。
  func evacuateToHostIfNeeded(in hostView: HarnessTabHostView?) {
    clearPendingComposerFocus()
    clearPendingAutoDockLanding()
    guard let hostView, hostView.ownsKeyRouting, let window = hostView.window,
      classifyResponder(window.firstResponder, in: hostView) != .search
    else { return }
    evacuateResponder(to: hostView, fallback: hostView, in: window)
  }

  private func shouldEvacuateOtherResponder(
    _ responder: NSResponder?,
    in hostView: HarnessTabHostView,
    for targetRegion: ContentRegion
  ) -> Bool {
    guard classifyResponder(responder, in: hostView) == .other else { return false }
    if let resolved = otherResponderRegion(responder, in: hostView) {
      return resolved == targetRegion
    }
    // アンカー未配置・空サイズ・領域外（単体テスト用未登録ビュー等）は安全側へフォールバックする。
    return true
  }

  /// 入力欄表示中なら入力欄、確認カード単体表示中または確認操作優先中なら確認カード本体、それ以外はホストを返す。
  private func composeFocusTargetOrHost(
    in hostView: HarnessTabHostView,
    canCompose: Bool,
    hasActiveInquiry: Bool,
    showsComposerInput: Bool
  ) -> NSResponder {
    if canCompose, showsComposerInput, let composer = composerTextView, composer.window != nil {
      return prepareComposerForFocus(composer)
    }
    if hasActiveInquiry, !showsComposerInput || preferredRegion == .inquiryDock,
      let dock = dockFocusView, dock.window != nil
    {
      preferInquiryDock(otherInput: false)
      return dock
    }
    return hostView
  }

  func evacuateResponder(
    to target: NSResponder,
    fallback hostView: HarnessTabHostView,
    in window: NSWindow
  ) {
    if window.firstResponder !== target, !window.makeFirstResponder(target), target !== hostView {
      _ = window.makeFirstResponder(hostView)
    }
    sync(firstResponder: window.firstResponder)
  }
}
