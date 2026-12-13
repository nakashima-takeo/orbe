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

  enum ActiveFocus: Equatable {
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
    }
  }

  func registerComposer(_ view: MessageTextView?) {
    if let view {
      guard composerTextView !== view else { return }
      composerTextView = view
      if view.window?.firstResponder === view {
        DispatchQueue.main.async { [weak self, weak view] in
          guard let self, let view, view.window?.firstResponder === view else { return }
          self.sync(firstResponder: view)
        }
      }
    } else {
      let currentResponder = composerTextView?.window?.firstResponder
      composerTextView = nil
      if activeFocus == .composer {
        sync(firstResponder: currentResponder)
      }
    }
  }

  func registerDockFocus(_ view: HarnessInquiryFocusView?) {
    if let view {
      guard dockFocusView !== view else { return }
      dockFocusView = view
      if view.window?.firstResponder === view {
        DispatchQueue.main.async { [weak self, weak view] in
          guard let self, let view, view.window?.firstResponder === view else { return }
          self.sync(firstResponder: view)
        }
      }
    } else {
      let currentResponder = dockFocusView?.window?.firstResponder
      dockFocusView = nil
      if activeFocus == .dock {
        sync(firstResponder: currentResponder)
      }
    }
  }

  func registerDockOther(_ view: MessageTextView?) {
    if let view {
      guard dockOtherTextView !== view else { return }
      dockOtherTextView = view
      if view.window?.firstResponder === view {
        DispatchQueue.main.async { [weak self, weak view] in
          guard let self, let view, view.window?.firstResponder === view else { return }
          self.sync(firstResponder: view)
        }
      }
    } else {
      let currentResponder = dockOtherTextView?.window?.firstResponder
      dockOtherTextView = nil
      if activeFocus == .dockOther {
        sync(firstResponder: currentResponder)
      }
    }
  }

  func preferComposer() {
    preferredRegion = .composer
    prefersOtherInput = false
  }

  func preferInquiryDock(otherInput: Bool = false) {
    preferredRegion = .inquiryDock
    prefersOtherInput = otherInput
  }

  /// `HarnessTabHostView.focusTarget` から呼ばれる焦点先解決。
  /// 確認ドックへ着地すべき直後に未マウントのときは `nil` を返して `preferredRegion` を保つ。
  func resolveFocusTarget(
    isLive: Bool,
    hasInquiries: Bool,
    isOtherInputAvailable: Bool
  ) -> NSResponder? {
    if isLive, hasInquiries, preferredRegion == .inquiryDock {
      if prefersOtherInput, isOtherInputAvailable,
        let other = dockOtherTextView, other.window != nil
      {
        return other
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
    hasInquiries: Bool
  ) {
    guard isLive, hasInquiries, preferredRegion == .inquiryDock,
      let dock = dockFocusView, dock.window != nil
    else { return }
    applyFocusIfOwned(dock, in: hostView)
  }

  /// 問い合わせがすべて解消されたとき、確認ドック側にあった焦点を入力欄へ戻す。
  func handleInquiriesEmptied(in hostView: HarnessTabHostView?, isLive: Bool) {
    let wasInDock =
      preferredRegion == .inquiryDock || activeFocus == .dock || activeFocus == .dockOther
    guard wasInDock else { return }
    preferComposer()
    guard isLive, let hostView, hostView.ownsKeyRouting, let window = hostView.window else {
      return
    }
    if window.firstResponder !== composerTextView {
      applyFocusIfOwned(composerTextView, in: hostView)
    }
  }

  /// キー裁定時の実 `firstResponder` 判定（`event.window == nil` の単体テスト時のみ `activeFocus` を参照）。
  func responderKind(for event: NSEvent, in hostView: HarnessTabHostView?) -> ResponderKind {
    guard let window = event.window else {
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
  }
}
