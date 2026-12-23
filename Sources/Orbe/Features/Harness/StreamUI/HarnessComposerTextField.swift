import AppKit
import SwiftUI

/// `MessageTextView` をハーネス下部入力欄・確認ドック「その他」自由入力欄・検索欄向けに包む共通ラッパ。
/// 欄専用 `UndoManager`・IME 変換状態の通知・非変換時 `↑↓` フック・自動伸縮を提供する。
struct HarnessComposerTextField: NSViewRepresentable {
  enum FocusSlot: Equatable {
    case composer
    case dockOther
    case search
  }

  let text: String
  let programmaticSerial: UInt64
  let discardUndo: Bool
  let placeholder: String
  let isEditable: Bool
  let maxLines: Int
  let metrics: MessageTextView.Metrics
  let focusCoordinator: HarnessFocusCoordinator
  let focusSlot: FocusSlot
  /// 改行を受けず、折り返さない 1 行の欄にする。
  var isSingleLine = false
  let onWindowAttached: (MessageTextView) -> Void
  let onUserTextChange: (String) -> Void
  let onCompositionChange: (Bool) -> Void
  let onCommit: () -> Void
  let onKeyCommand: (MessageTextView.KeyCommand) -> Bool

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    let textView = MessageTextView(metrics: metrics)
    textView.delegate = context.coordinator
    textView.allowsNewlines = !isSingleLine
    textView.wrapsLines = !isSingleLine
    textView.isEditable = isEditable
    textView.placeholder = placeholder
    textView.placeholderColor = Theme.Color.harnessTextSubtle
    textView.setAccessibilityLabel(placeholder)
    wireCallbacks(on: textView, coordinator: context.coordinator)
    context.coordinator.syncFromModel(text, discardUndo: true, in: textView)
    Self.registerTextView(textView, in: focusCoordinator, slot: focusSlot)

    let scroll = MessageScrollView()
    scroll.documentView = textView
    scroll.drawsBackground = false
    scroll.borderType = .noBorder
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    scroll.hasHorizontalScroller = false
    textView.autoresizingMask = [.width]
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    let coordinator = context.coordinator
    coordinator.field = self
    guard let textView = scroll.documentView as? MessageTextView else { return }
    textView.applyMetrics(metrics)
    textView.placeholder = placeholder
    textView.isEditable = isEditable
    // 焦点の着地で先に編集可能へ切り替わっていても、描画側の切替を起点にキャレットの点滅を再開させる。
    let becameEditable = !coordinator.lastAppliedEditable && isEditable
    coordinator.lastAppliedEditable = isEditable
    if becameEditable, textView.window?.firstResponder === textView {
      textView.updateInsertionPointStateAndRestartTimer(true)
    }
    textView.setAccessibilityLabel(placeholder)
    if coordinator.focusCoordinator !== focusCoordinator || coordinator.focusSlot != focusSlot {
      if let oldCoordinator = coordinator.focusCoordinator {
        Self.unregisterTextView(textView, from: oldCoordinator, slot: coordinator.focusSlot)
      }
      coordinator.focusCoordinator = focusCoordinator
      coordinator.focusSlot = focusSlot
      Self.registerTextView(textView, in: focusCoordinator, slot: focusSlot)
    }

    if coordinator.lastProgrammaticSerial != programmaticSerial {
      coordinator.lastProgrammaticSerial = programmaticSerial
      coordinator.syncFromModel(text, discardUndo: discardUndo, in: textView)
    } else if text != coordinator.lastSyncedText, textView.string != text, !textView.hasMarkedText()
    {
      coordinator.syncFromModel(text, discardUndo: true, in: textView)
    }
  }

  static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
    coordinator.field.onCompositionChange(false)
    if let textView = scroll.documentView as? MessageTextView,
      let focusCoordinator = coordinator.focusCoordinator
    {
      Self.unregisterTextView(textView, from: focusCoordinator, slot: coordinator.focusSlot)
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context)
    -> CGSize?
  {
    let width = proposal.width ?? scroll.frame.width
    guard let textView = scroll.documentView as? MessageTextView else { return nil }
    return CGSize(
      width: width,
      height: textView.fittingHeight(width: width, maxLines: maxLines)
    )
  }

  private func wireCallbacks(on textView: MessageTextView, coordinator: Coordinator) {
    textView.onWindow = { [weak coordinator, weak textView] in
      guard let coordinator, let textView else { return }
      coordinator.field.onWindowAttached(textView)
    }
    textView.onCommit = { [weak coordinator] in
      coordinator?.field.onCommit()
    }
    textView.onComposition = { [weak coordinator] composition in
      coordinator?.field.onCompositionChange(!composition.isEmpty)
    }
    textView.onKeyCommand = { [weak coordinator] command in
      coordinator?.field.onKeyCommand(command) ?? false
    }
  }

  @MainActor
  private static func registerTextView(
    _ textView: MessageTextView,
    in coordinator: HarnessFocusCoordinator,
    slot: FocusSlot
  ) {
    switch slot {
    case .composer: coordinator.registerComposer(textView)
    case .dockOther: coordinator.registerDockOther(textView)
    case .search: coordinator.registerSearch(textView)
    }
  }

  @MainActor
  private static func unregisterTextView(
    _ textView: MessageTextView,
    from coordinator: HarnessFocusCoordinator,
    slot: FocusSlot
  ) {
    switch slot {
    case .composer: coordinator.unregisterComposer(textView)
    case .dockOther: coordinator.unregisterDockOther(textView)
    case .search: coordinator.unregisterSearch(textView)
    }
  }

  @MainActor
  final class Coordinator: NSObject, NSTextViewDelegate {
    var field: HarnessComposerTextField
    weak var focusCoordinator: HarnessFocusCoordinator?
    var focusSlot: FocusSlot
    var lastProgrammaticSerial: UInt64
    var lastSyncedText: String
    /// 描画側が最後に反映した編集可否（`MessageTextView.isEditable` とは独立に差分を取る）。
    var lastAppliedEditable: Bool
    var isSyncing = false
    private let undo = UndoManager()

    init(_ field: HarnessComposerTextField) {
      self.field = field
      self.focusCoordinator = field.focusCoordinator
      self.focusSlot = field.focusSlot
      self.lastProgrammaticSerial = field.programmaticSerial
      self.lastSyncedText = field.text
      self.lastAppliedEditable = field.isEditable
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undo }

    func textDidChange(_ notification: Notification) {
      guard !isSyncing, let textView = notification.object as? NSTextView else { return }
      lastSyncedText = textView.string
      field.onUserTextChange(textView.string)
    }

    func syncFromModel(_ text: String, discardUndo: Bool, in textView: MessageTextView) {
      isSyncing = true
      defer { isSyncing = false }
      textView.applyProgrammaticText(text, discardUndo: discardUndo)
      lastSyncedText = textView.string
    }
  }
}
