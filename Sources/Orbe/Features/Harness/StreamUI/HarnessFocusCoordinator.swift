import AppKit
import SwiftUI

/// 確認・許可ドックの非テキスト操作域に配置する純粋フォーカサー。
/// キー裁定は主窓 `OrbeWindow.sendEvent` 単一関門に集約するため自身ではキー処理を行わない。
final class HarnessInquiryFocusView: NSView {
  var onWindow: (() -> Void)?

  override var acceptsFirstResponder: Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil {
      DispatchQueue.main.async { [weak self] in self?.onWindow?() }
    }
  }

  override func keyDown(with event: NSEvent) {}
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

  private(set) var preferredRegion: Region = .composer
  private(set) var activeFocus: ActiveFocus = .none

  @ObservationIgnored var onActiveFocusChange: ((ActiveFocus) -> Void)?
  @ObservationIgnored private var prefersOtherInput = false
  @ObservationIgnored weak var composerTextView: MessageTextView?
  @ObservationIgnored weak var dockFocusView: HarnessInquiryFocusView?
  @ObservationIgnored weak var dockOtherTextView: MessageTextView?

  var isDockFocused: Bool {
    activeFocus == .dock || activeFocus == .dockOther
  }

  /// `WindowController.firstResponderDidChange` または `dismantleNSView` から呼ばれる唯一の同期口。
  func sync(firstResponder: NSResponder?) {
    let nextFocus: ActiveFocus
    if let responder = firstResponder, responder === composerTextView {
      nextFocus = .composer
      preferredRegion = .composer
      prefersOtherInput = false
    } else if let responder = firstResponder, responder === dockOtherTextView {
      nextFocus = .dockOther
      preferredRegion = .inquiryDock
      prefersOtherInput = true
    } else if let responder = firstResponder, responder === dockFocusView {
      nextFocus = .dock
      preferredRegion = .inquiryDock
      prefersOtherInput = false
    } else {
      nextFocus = .none
    }
    if activeFocus != nextFocus {
      activeFocus = nextFocus
      onActiveFocusChange?(nextFocus)
    }
  }

  func registerComposer(_ view: MessageTextView) {
    registerView(view, keyPath: \.composerTextView)
  }

  func unregisterComposer(_ view: MessageTextView) {
    unregisterView(view, keyPath: \.composerTextView, focus: .composer)
  }

  func registerDockFocus(_ view: HarnessInquiryFocusView) {
    registerView(view, keyPath: \.dockFocusView)
  }

  func unregisterDockFocus(_ view: HarnessInquiryFocusView) {
    unregisterView(view, keyPath: \.dockFocusView, focus: .dock)
  }

  func registerDockOther(_ view: MessageTextView) {
    registerView(view, keyPath: \.dockOtherTextView)
  }

  func unregisterDockOther(_ view: MessageTextView) {
    unregisterView(view, keyPath: \.dockOtherTextView, focus: .dockOther)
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

  /// `HarnessTabHostView.focusTarget` から呼ばれる焦点先解決。
  /// 確認ドックへ着地すべき直後に未マウントのときは `nil` を返して `preferredRegion` を保つ。
  func resolveFocusTarget(
    isLive: Bool,
    hasInquiries: Bool,
    isOtherInputAvailable: Bool
  ) -> NSResponder? {
    if isLive, hasInquiries, preferredRegion == .inquiryDock {
      if prefersOtherInput {
        if isOtherInputAvailable {
          if let other = dockOtherTextView, other.window != nil {
            return other
          }
          return nil
        }
        prefersOtherInput = false
      }
      if let dock = dockFocusView, dock.window != nil {
        return dock
      }
      return nil
    }
    if isLive, let composer = composerTextView, composer.window != nil {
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

  func focusComposer(in hostView: HarnessTabHostView?) {
    preferComposer()
    applyFocusIfOwned(composerTextView, in: hostView)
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
    isOtherInputAvailable: Bool
  ) {
    guard isLive, let hostView, hostView.ownsKeyRouting,
      let window = hostView.window, window.firstResponder === hostView
    else { return }
    guard
      let target = resolveFocusTarget(
        isLive: isLive,
        hasInquiries: hasInquiries,
        isOtherInputAvailable: isOtherInputAvailable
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
    if prefersOtherInput {
      if isOtherInputAvailable {
        guard let other = dockOtherTextView, other.window != nil else { return }
        applyFocusIfOwned(other, in: hostView)
        return
      }
      prefersOtherInput = false
    }
    guard let dock = dockFocusView, dock.window != nil else { return }
    applyFocusIfOwned(dock, in: hostView)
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

  /// 問い合わせがすべて解消されたとき、確認ドック側にあった焦点を入力欄（非ライブ時はホスト）へ戻す。
  func handleInquiriesEmptied(in hostView: HarnessTabHostView?, isLive: Bool) {
    let wasInDock =
      preferredRegion == .inquiryDock || activeFocus == .dock || activeFocus == .dockOther
    guard wasInDock else { return }
    preferComposer()
    guard let hostView, hostView.ownsKeyRouting, let window = hostView.window else {
      return
    }
    if isLive {
      if window.firstResponder !== composerTextView {
        applyFocusIfOwned(composerTextView, in: hostView)
      }
    } else {
      evacuateToHostIfNeeded(in: hostView, regions: [.dock, .dockOther])
    }
  }

  /// 除去予定の焦点域に現在フォーカスがあるとき、同期的に `hostView` へ退避する。
  func evacuateToHostIfNeeded(
    in hostView: HarnessTabHostView?,
    regions: Set<ActiveFocus>
  ) {
    guard let hostView, hostView.ownsKeyRouting, let window = hostView.window else { return }
    let responder = window.firstResponder
    let matchesResponder =
      (regions.contains(.composer) && responder != nil && responder === composerTextView)
      || (regions.contains(.dock) && responder != nil && responder === dockFocusView)
      || (regions.contains(.dockOther) && responder != nil && responder === dockOtherTextView)
    guard matchesResponder || regions.contains(activeFocus) else { return }
    if responder !== hostView {
      window.makeFirstResponder(hostView)
    }
    sync(firstResponder: window.firstResponder)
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
    let responder = window.firstResponder
    if let responder, responder === composerTextView { return .composer }
    if let responder, responder === dockOtherTextView { return .dockOther }
    if let responder, responder === dockFocusView { return .dock }
    if let responder, let hostView, responder === hostView { return .host }
    return .other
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
    keyPath: ReferenceWritableKeyPath<HarnessFocusCoordinator, V?>
  ) {
    guard self[keyPath: keyPath] !== view else { return }
    self[keyPath: keyPath] = view
    if view.window?.firstResponder === view {
      DispatchQueue.main.async { [weak self, weak view] in
        guard let self, let view, view.window?.firstResponder === view else { return }
        self.sync(firstResponder: view)
      }
    }
  }

  private func unregisterView<V: NSView>(
    _ view: V,
    keyPath: ReferenceWritableKeyPath<HarnessFocusCoordinator, V?>,
    focus: ActiveFocus
  ) {
    guard self[keyPath: keyPath] === view else { return }
    let currentResponder = view.window?.firstResponder
    self[keyPath: keyPath] = nil
    if activeFocus == focus {
      sync(firstResponder: currentResponder)
    }
  }
}
