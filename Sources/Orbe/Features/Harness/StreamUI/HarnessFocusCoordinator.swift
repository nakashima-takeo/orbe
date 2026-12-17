import AppKit
import SwiftUI

/// `NSViewRepresentable` の新旧ビュー交差でも新ビュー参照を失わないための弱参照リスト。
private struct WeakViewList<V: NSView> {
  private struct Entry {
    weak var view: V?
  }

  private var entries: [Entry] = []

  var isEmpty: Bool {
    entries.allSatisfy { $0.view == nil }
  }

  /// 死参照を除き、未登録時のみ末尾へ追加する。
  @discardableResult
  mutating func register(_ view: V) -> Bool {
    pruneDead()
    guard !entries.contains(where: { $0.view === view }) else { return false }
    entries.append(Entry(view: view))
    return true
  }

  /// 死参照を除き、`===` 一致要素のみを削除する。
  @discardableResult
  mutating func unregister(_ view: V) -> Bool {
    pruneDead()
    let before = entries.count
    entries.removeAll { $0.view === view }
    return entries.count != before
  }

  /// ウィンドウ所属済みの最新生存要素を優先し、無ければ最新生存要素を返す。
  var preferred: V? {
    if let mounted = entries.last(where: { $0.view?.window != nil })?.view {
      return mounted
    }
    return entries.last(where: { $0.view != nil })?.view
  }

  func contains(_ responder: NSResponder) -> Bool {
    entries.contains { $0.view === responder }
  }

  private mutating func pruneDead() {
    entries.removeAll { $0.view == nil }
  }
}

/// ハーネスタブ内の 4 焦点域（ホスト・下部入力欄・確認ドック選択域・ドック「その他」入力欄）を
/// AppKit の実 `firstResponder` を単一真実源として調停する。
@MainActor
@Observable
final class HarnessFocusCoordinator {
  enum Region: Equatable {
    case composer
    case inquiryDock
  }

  enum ActiveFocus: Equatable, Hashable {
    case none
    case composer
    case dock
    case dockOther
  }

  enum ResponderKind: Equatable {
    case composer
    case dock
    case dockOther
    case host
    case other
  }

  /// `.other` テキスト選択ビューの所在を判別する 4 画面領域。
  enum ContentRegion: Equatable, Hashable, CaseIterable {
    case stream
    case dock
    case banner
    case statePanel
  }

  private(set) var preferredRegion: Region = .composer
  private(set) var activeFocus: ActiveFocus = .none

  @ObservationIgnored var onActiveFocusChange: ((ActiveFocus) -> Void)?
  @ObservationIgnored var prefersOtherInput = false
  /// 未マウントの入力欄（確認待ち中の予約入力・問い合わせ解消直後）へ、マウント時に着地させる要求。
  @ObservationIgnored private(set) var pendingComposerFocus = false
  @ObservationIgnored private var composerViews = WeakViewList<MessageTextView>()
  @ObservationIgnored private var dockFocusViews = WeakViewList<HarnessInquiryFocusView>()
  @ObservationIgnored private var dockOtherViews = WeakViewList<MessageTextView>()
  @ObservationIgnored private var regionAnchorViews: [ContentRegion: WeakViewList<NSView>] = [:]

  var composerTextView: MessageTextView? { composerViews.preferred }
  var dockFocusView: HarnessInquiryFocusView? { dockFocusViews.preferred }
  var dockOtherTextView: MessageTextView? { dockOtherViews.preferred }

  var isDockFocused: Bool {
    activeFocus == .dock || activeFocus == .dockOther
  }

  /// `WindowController.firstResponderDidChange` または `dismantleNSView` から呼ばれる唯一の同期口。
  func sync(firstResponder: NSResponder?) {
    let nextFocus: ActiveFocus
    if let responder = firstResponder, composerViews.contains(responder) {
      nextFocus = .composer
      preferredRegion = .composer
      prefersOtherInput = false
    } else if let responder = firstResponder, dockOtherViews.contains(responder) {
      nextFocus = .dockOther
      preferredRegion = .inquiryDock
      prefersOtherInput = true
    } else if let responder = firstResponder, dockFocusViews.contains(responder) {
      nextFocus = .dock
      preferredRegion = .inquiryDock
      prefersOtherInput = false
    } else {
      nextFocus = .none
    }
    if nextFocus != .none {
      pendingComposerFocus = false
    }
    if activeFocus != nextFocus {
      activeFocus = nextFocus
      onActiveFocusChange?(nextFocus)
    }
  }

  func registerComposer(_ view: MessageTextView) {
    registerView(view, list: \.composerViews)
  }

  func unregisterComposer(_ view: MessageTextView) {
    unregisterView(view, list: \.composerViews, focus: .composer)
  }

  func registerDockFocus(_ view: HarnessInquiryFocusView) {
    registerView(view, list: \.dockFocusViews)
  }

  func unregisterDockFocus(_ view: HarnessInquiryFocusView) {
    unregisterView(view, list: \.dockFocusViews, focus: .dock)
  }

  func registerDockOther(_ view: MessageTextView) {
    registerView(view, list: \.dockOtherViews)
  }

  func unregisterDockOther(_ view: MessageTextView) {
    unregisterView(view, list: \.dockOtherViews, focus: .dockOther)
  }

  func registerRegionAnchor(_ view: NSView, for region: ContentRegion) {
    regionAnchorViews[region, default: WeakViewList()].register(view)
  }

  func unregisterRegionAnchor(_ view: NSView, for region: ContentRegion) {
    guard var list = regionAnchorViews[region] else { return }
    list.unregister(view)
    if list.isEmpty {
      regionAnchorViews.removeValue(forKey: region)
    } else {
      regionAnchorViews[region] = list
    }
  }

  func anchorView(for region: ContentRegion) -> NSView? {
    regionAnchorViews[region]?.preferred
  }

  func preferComposer() {
    preferredRegion = .composer
    prefersOtherInput = false
  }

  func preferInquiryDock(otherInput: Bool = false) {
    preferredRegion = .inquiryDock
    prefersOtherInput = otherInput
  }

  func clearOtherInputPreference() {
    prefersOtherInput = false
  }

  /// `HarnessTabHostView.focusTarget` から呼ばれる純粋な焦点先解決。
  /// 確認カードは利用者が確認側を選んでいるときだけ返す。到着で自動的に畳んだ入力欄の焦点復帰では
  /// `nil` を返してホストへ着地させ、打鍵が意図せず承認にならないようにする。着地先が未マウントのときも
  /// `nil` を返して `preferredRegion` を保つ。
  func resolveFocusTarget(
    isLive: Bool,
    hasInquiries: Bool,
    isOtherInputAvailable: Bool,
    showsComposerInput: Bool
  ) -> NSResponder? {
    if isLive, hasInquiries, preferredRegion == .inquiryDock {
      return resolveDockFocusTarget(isOtherInputAvailable: isOtherInputAvailable)
    }
    if isLive, showsComposerInput, let composer = composerTextView, composer.window != nil {
      return composer
    }
    return nil
  }

  /// 他面・オーバーレイ表示中の焦点強奪を防ぐため `ownsKeyRouting` 成立時のみ移譲する。
  func applyFocusIfOwned(_ target: NSResponder?, in hostView: HarnessTabHostView?) {
    guard let hostView, hostView.ownsKeyRouting, let window = hostView.window, let target else {
      return
    }
    if window.firstResponder !== target {
      window.makeFirstResponder(target)
    }
  }

  /// 入力欄への着地要求。マウント済みなら即移し、未マウントなら現在焦点をホストへ同期移譲してから
  /// マウント時の遅延着地（`applyPendingComposerFocusIfOwned`）を待つ（確認カード側との競合を断つ）。
  func requestComposerFocus(in hostView: HarnessTabHostView?) {
    preferComposer()
    if let composer = composerTextView, composer.window != nil {
      pendingComposerFocus = false
      applyFocusIfOwned(composer, in: hostView)
      return
    }
    pendingComposerFocus = true
    applyFocusIfOwned(hostView, in: hostView)
  }

  /// マウントされた入力欄へ待機中の着地要求を反映する。
  func applyPendingComposerFocusIfOwned(
    in hostView: HarnessTabHostView?,
    isLive: Bool,
    showsComposerInput: Bool
  ) {
    guard isLive, showsComposerInput, pendingComposerFocus,
      let composer = composerTextView, composer.window != nil
    else { return }
    applyFocusIfOwned(composer, in: hostView)
    pendingComposerFocus = false
  }

  /// 遅延着地要求を待機状態にする（問い合わせ全解消でホストへ退避した直後など）。
  func markPendingComposerFocus() {
    pendingComposerFocus = true
  }

  func clearPendingComposerFocus() {
    pendingComposerFocus = false
  }

  func focusInquiryDock(in hostView: HarnessTabHostView?) {
    preferInquiryDock(otherInput: false)
    applyFocusIfOwned(dockFocusView, in: hostView)
  }

  func focusDockOther(in hostView: HarnessTabHostView?) {
    preferInquiryDock(otherInput: true)
    applyFocusIfOwned(dockOtherTextView, in: hostView)
  }

  /// 接続完了時（`.fresh`/`.saved` → `.live`）の着地。ホスト自身が焦点を握る場合のみ移す。
  func applyLiveLandingIfOwned(
    in hostView: HarnessTabHostView?,
    isLive: Bool,
    hasInquiries: Bool,
    isOtherInputAvailable: Bool,
    showsComposerInput: Bool
  ) {
    guard isLive, let hostView, hostView.ownsKeyRouting,
      let window = hostView.window, window.firstResponder === hostView
    else { return }
    guard
      let target = resolveFocusTarget(
        isLive: isLive,
        hasInquiries: hasInquiries,
        isOtherInputAvailable: isOtherInputAvailable,
        showsComposerInput: showsComposerInput
      )
    else { return }
    window.makeFirstResponder(target)
  }

  /// 遅延マウントした確認ドックへ待機中のドック着地要求を反映する。
  func applyPendingDockFocusIfOwned(
    in hostView: HarnessTabHostView?,
    isLive: Bool,
    hasInquiries: Bool,
    isOtherInputAvailable: Bool
  ) {
    guard isLive, hasInquiries, preferredRegion == .inquiryDock else { return }
    if prefersOtherInput, !isOtherInputAvailable {
      prefersOtherInput = false
    }
    guard let target = resolveDockFocusTarget(isOtherInputAvailable: isOtherInputAvailable) else {
      return
    }
    applyFocusIfOwned(target, in: hostView)
  }

  /// 遅延マウントした「その他（自由入力）」欄へ待機中の着地要求を反映する。
  func applyPendingDockOtherFocusIfOwned(
    in hostView: HarnessTabHostView?,
    isLive: Bool,
    hasInquiries: Bool,
    isOtherInputAvailable: Bool
  ) {
    guard isLive, hasInquiries, preferredRegion == .inquiryDock,
      prefersOtherInput, isOtherInputAvailable,
      let other = dockOtherTextView, other.window != nil
    else { return }
    applyFocusIfOwned(other, in: hostView)
  }

  /// キー裁定時の実 `firstResponder` 判定（ウィンドウ不在の単体テスト時のみ `activeFocus` を参照）。
  func responderKind(for event: NSEvent, in hostView: HarnessTabHostView?) -> ResponderKind {
    guard let window = event.window ?? hostView?.window else {
      switch activeFocus {
      case .composer: return .composer
      case .dock: return .dock
      case .dockOther: return .dockOther
      case .none: return .host
      }
    }
    return classifyResponder(window.firstResponder, in: hostView)
  }

  /// 単体テストおよびプレビュー用に `activeFocus` を明示設定する。
  func setSimulatedFocus(_ focus: ActiveFocus) {
    let changed = activeFocus != focus
    activeFocus = focus
    switch focus {
    case .composer:
      preferredRegion = .composer
      prefersOtherInput = false
    case .dock:
      preferredRegion = .inquiryDock
      prefersOtherInput = false
    case .dockOther:
      preferredRegion = .inquiryDock
      prefersOtherInput = true
    case .none:
      break
    }
    if changed {
      onActiveFocusChange?(focus)
    }
  }

  private func registerView<V: NSView>(
    _ view: V,
    list: ReferenceWritableKeyPath<HarnessFocusCoordinator, WeakViewList<V>>
  ) {
    guard self[keyPath: list].register(view) else { return }
    if view.window?.firstResponder === view {
      DispatchQueue.main.async { [weak self, weak view] in
        guard let self, let view, view.window?.firstResponder === view else { return }
        self.sync(firstResponder: view)
      }
    }
  }

  private func unregisterView<V: NSView>(
    _ view: V,
    list: ReferenceWritableKeyPath<HarnessFocusCoordinator, WeakViewList<V>>,
    focus: ActiveFocus
  ) {
    guard self[keyPath: list].unregister(view) else { return }
    let currentResponder =
      view.window?.firstResponder ?? self[keyPath: list].preferred?.window?.firstResponder
    if activeFocus == focus {
      sync(firstResponder: currentResponder)
    }
  }

  func classifyResponder(
    _ responder: NSResponder?,
    in hostView: HarnessTabHostView?
  ) -> ResponderKind {
    if let responder, composerViews.contains(responder) { return .composer }
    if let responder, dockOtherViews.contains(responder) { return .dockOther }
    if let responder, dockFocusViews.contains(responder) { return .dock }
    if let responder, let hostView, responder === hostView { return .host }
    return .other
  }

  private func resolveDockFocusTarget(isOtherInputAvailable: Bool) -> NSResponder? {
    if prefersOtherInput, isOtherInputAvailable {
      if let other = dockOtherTextView, other.window != nil {
        return other
      }
      return nil
    }
    if let dock = dockFocusView, dock.window != nil {
      return dock
    }
    return nil
  }
}
