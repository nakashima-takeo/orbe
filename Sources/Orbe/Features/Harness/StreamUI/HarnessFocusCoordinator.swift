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

  /// 焦点先解決・遅延着地直前ガードに必要な画面状態の束。
  struct FocusResolutionContext {
    let canCompose: Bool
    let hasActiveInquiry: Bool
    let isOtherInputAvailable: Bool
    let showsComposerInput: Bool
    let isComposerDraftEmpty: Bool
    let isComposerComposing: Bool
    let hasActiveHarnessTextSelection: Bool
  }

  private(set) var preferredRegion: Region = .composer
  private(set) var activeFocus: ActiveFocus = .none

  @ObservationIgnored var onActiveFocusChange: ((ActiveFocus, ActiveFocus) -> Void)?
  @ObservationIgnored var allowsActiveFocus: () -> Bool = { true }
  @ObservationIgnored var prefersOtherInput = false
  /// 未マウントの入力欄（問い合わせ解消直後）へ、マウント時に着地させる要求。
  @ObservationIgnored private(set) var pendingComposerFocus = false
  /// 問い合わせ 0→1 到着時の未確定な自動着地要求（着地直前の第 2 ガードを通過して初めて確定する）。
  @ObservationIgnored private(set) var pendingAutoDockLanding = false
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

  /// `WindowController.syncActiveHarnessFocus`・同期退避・ビュー登録／解除から呼ばれる唯一の同期口。
  /// `allowsActiveFocus()` が偽（オーバーレイ表示中・ウィンドウ非 key・非前面タブ）の間は `nil` 扱いで `.none` へ正規化する。
  func sync(firstResponder: NSResponder?) {
    let effectiveResponder = allowsActiveFocus() ? firstResponder : nil
    let nextFocus: ActiveFocus
    if let responder = effectiveResponder, composerViews.contains(responder) {
      nextFocus = .composer
      preferredRegion = .composer
      prefersOtherInput = false
    } else if let responder = effectiveResponder, dockOtherViews.contains(responder) {
      nextFocus = .dockOther
      preferredRegion = .inquiryDock
      prefersOtherInput = true
    } else if let responder = effectiveResponder, dockFocusViews.contains(responder) {
      nextFocus = .dock
      preferredRegion = .inquiryDock
      prefersOtherInput = false
    } else {
      nextFocus = .none
    }
    if nextFocus != .none {
      pendingComposerFocus = false
      pendingAutoDockLanding = false
    }
    if activeFocus != nextFocus {
      let previous = activeFocus
      activeFocus = nextFocus
      onActiveFocusChange?(previous, nextFocus)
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
    pendingAutoDockLanding = false
  }

  func preferInquiryDock(otherInput: Bool = false) {
    preferredRegion = .inquiryDock
    prefersOtherInput = otherInput
    pendingAutoDockLanding = false
  }

  func clearOtherInputPreference() {
    prefersOtherInput = false
  }

  func markPendingAutoDockLanding() {
    pendingAutoDockLanding = true
  }

  func clearPendingAutoDockLanding() {
    pendingAutoDockLanding = false
  }

  /// 入力欄へ焦点を移す直前に、編集可能への切替を描画更新より先に反映する（同じ入力欄が
  /// 入力不可から入力可へ変わった直後でも、キャレットと変換入力が効く状態で着地させる）。
  func prepareComposerForFocus(_ composer: MessageTextView) -> MessageTextView {
    if !composer.isEditable { composer.isEditable = true }
    return composer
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
      applyFocusIfOwned(prepareComposerForFocus(composer), in: hostView)
      return
    }
    pendingComposerFocus = true
    applyFocusIfOwned(hostView, in: hostView)
  }

  /// 打鍵・貼り付けを受けさせるため入力欄へ焦点を移し、移した入力欄を返す。対象はホスト面と読み取り専用の選択ビューに
  /// 焦点があるときだけで、確認カード（選択できる文字を含む）と編集可能な欄からは奪わない。続けて同じイベントを配送できるよう、
  /// 入力コンテキストも同期的に切り替える。
  @discardableResult
  func returnFocusToComposerForInput(
    in hostView: HarnessTabHostView?,
    canCompose: Bool,
    showsComposerInput: Bool
  ) -> MessageTextView? {
    guard canCompose, showsComposerInput, let hostView, hostView.ownsKeyRouting,
      let window = hostView.window
    else { return nil }
    guard canYieldFocusToComposer(window.firstResponder, in: hostView),
      let composer = composerTextView, composer.window === window
    else { return nil }
    preferComposer()
    let target = prepareComposerForFocus(composer)
    guard window.makeFirstResponder(target), window.firstResponder === target else { return nil }
    if let context = target.inputContext, NSTextInputContext.current !== context {
      context.activate()
    }
    return target
  }

  private func canYieldFocusToComposer(
    _ responder: NSResponder?, in hostView: HarnessTabHostView
  ) -> Bool {
    switch classifyResponder(responder, in: hostView) {
    case .host: true
    case .other:
      !Self.isEditableTextInput(responder)
        && otherResponderRegion(responder, in: hostView) != .dock
    case .composer, .dock, .dockOther: false
    }
  }

  private static func isEditableTextInput(_ responder: NSResponder?) -> Bool {
    if let textView = responder as? NSTextView { return textView.isEditable }
    if let textField = responder as? NSTextField { return textField.isEditable }
    return false
  }

  /// マウントされた入力欄へ待機中の着地要求を反映する。
  func applyPendingComposerFocusIfOwned(
    in hostView: HarnessTabHostView?,
    canCompose: Bool,
    showsComposerInput: Bool
  ) {
    guard canCompose, showsComposerInput, pendingComposerFocus,
      let composer = composerTextView, composer.window != nil
    else { return }
    applyFocusIfOwned(prepareComposerForFocus(composer), in: hostView)
    pendingComposerFocus = false
  }

  /// 遅延着地要求を待機状態にする（問い合わせ全解消でホストへ退避した直後など）。
  func markPendingComposerFocus() {
    pendingComposerFocus = true
  }

  func clearPendingComposerFocus() {
    pendingComposerFocus = false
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
    let previous = activeFocus
    let changed = previous != focus
    activeFocus = focus
    switch focus {
    case .composer:
      preferComposer()
    case .dock:
      preferInquiryDock(otherInput: false)
    case .dockOther:
      preferInquiryDock(otherInput: true)
    case .none:
      break
    }
    if changed {
      onActiveFocusChange?(previous, focus)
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

  func resolveDockFocusTarget(isOtherInputAvailable: Bool) -> NSResponder? {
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
