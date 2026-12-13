import AppKit
import SwiftUI

/// ローカル指示編集用の複数行テキストエディタ（`MessageTextView` ベース）。
/// 6〜10 行の範囲で伸縮し、`textDidChange` と `onComposition("")` の二重経路で IME 確定を捕捉する。
struct InstructionTextEditor: NSViewRepresentable {
  @Binding var text: String
  let placeholder: String
  let focusToken: Int
  let activeTabKey: String
  var syncRevision = 0
  let onFocusChange: (Bool) -> Void
  let onEscape: () -> Void

  static let minLines = 6
  static let maxLines = 10
  static let metrics = MessageTextView.Metrics(
    font: Theme.Typography.code, height: 20, lineHeight: 20, leading: 0, trailing: 0)

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    let textView = MessageTextView(metrics: Self.metrics)
    context.coordinator.textView = textView
    textView.delegate = context.coordinator
    textView.allowsNewlines = true
    textView.onCommit = nil
    textView.smartInsertDeleteEnabled = false
    textView.isAutomaticSpellingCorrectionEnabled = false
    textView.isGrammarCheckingEnabled = false
    textView.isAutomaticTextCompletionEnabled = false
    textView.inlinePredictionType = .no
    textView.mathExpressionCompletionType = .no
    textView.writingToolsBehavior = .none
    textView.placeholderColor = Theme.Color.textMuted
    textView.placeholder = placeholder
    wireTextViewCallbacks(textView, coordinator: context.coordinator)
    textView.setAccessibilityLabel(placeholder)
    context.coordinator.syncFromModel(text, in: textView)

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
    coordinator.isUpdatingView = true
    defer { coordinator.isUpdatingView = false }
    coordinator.editor = self
    guard let textView = scroll.documentView as? MessageTextView else { return }
    textView.placeholder = placeholder

    let switchedTab = coordinator.lastActiveTabKey != activeTabKey
    let revised = coordinator.lastSyncRevision != syncRevision
    let externalTextChanged = text != coordinator.lastSyncedText
    if switchedTab || revised || externalTextChanged {
      coordinator.lastActiveTabKey = activeTabKey
      coordinator.lastSyncRevision = syncRevision
      coordinator.syncFromModel(text, in: textView)
    } else if textView.string != text, !textView.hasMarkedText() {
      coordinator.syncFromModel(text, in: textView)
    }

    if coordinator.lastFocusToken != focusToken {
      coordinator.lastFocusToken = focusToken
      let moveCaretToEnd = switchedTab || revised
      coordinator.scheduleFocus(in: textView, moveCaretToEnd: moveCaretToEnd)
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context)
    -> CGSize?
  {
    let width = proposal.width ?? scroll.frame.width
    guard let textView = scroll.documentView as? MessageTextView else { return nil }
    let lineHeight = Self.metrics.lineHeight ?? Self.metrics.height
    let minHeight = CGFloat(Self.minLines) * lineHeight
    let fitted = textView.fittingHeight(width: width, maxLines: Self.maxLines)
    return CGSize(width: width, height: max(minHeight, fitted))
  }

  private func wireTextViewCallbacks(_ textView: MessageTextView, coordinator: Coordinator) {
    textView.onFocus = { [weak coordinator] focused in
      guard let coordinator else { return }
      if coordinator.isUpdatingView {
        DispatchQueue.main.async { [weak coordinator] in
          coordinator?.editor.onFocusChange(focused)
        }
      } else {
        coordinator.editor.onFocusChange(focused)
      }
    }
    textView.onWindow = { [weak coordinator] in
      coordinator?.focusTextView(moveCaretToEnd: true)
    }
    textView.onEscape = { [weak coordinator] in
      coordinator?.editor.onEscape()
    }
    // 変換なし確定・フォーカス移動確定など `textDidChange` が発火しない `unmarkText()` 経路を補完する。
    textView.onComposition = { [weak coordinator, weak textView] composition in
      guard let coordinator, let textView,
        composition.isEmpty,
        !coordinator.isSyncing,
        !coordinator.isUpdatingView,
        !textView.hasMarkedText()
      else { return }
      coordinator.syncToModel(from: textView)
    }
  }

  @MainActor
  final class Coordinator: NSObject, NSTextViewDelegate {
    var editor: InstructionTextEditor
    weak var textView: MessageTextView?
    var lastFocusToken: Int
    var lastActiveTabKey: String
    var lastSyncRevision: Int
    var lastSyncedText: String
    var isSyncing = false
    var isUpdatingView = false
    private let undo = UndoManager()

    init(_ editor: InstructionTextEditor) {
      self.editor = editor
      self.lastFocusToken = editor.focusToken
      self.lastActiveTabKey = editor.activeTabKey
      self.lastSyncRevision = editor.syncRevision
      self.lastSyncedText = editor.text
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undo }

    func textDidChange(_ notification: Notification) {
      guard !isSyncing,
        let textView = notification.object as? MessageTextView,
        !textView.hasMarkedText()
      else { return }
      syncToModel(from: textView)
    }

    func syncToModel(from textView: MessageTextView) {
      let current = textView.string
      lastSyncedText = current
      if editor.text != current {
        editor.text = current
      }
    }

    /// モデル側の文字列で入力欄を置き換える。同期中は書き戻しを遮断し、変換中文字も破棄する。
    func syncFromModel(_ text: String, in textView: MessageTextView) {
      isSyncing = true
      defer { isSyncing = false }
      if textView.hasMarkedText() {
        textView.confirmComposition()
      }
      textView.replaceDiscardingUndo(with: text)
      let end = (text as NSString).length
      textView.setSelectedRange(NSRange(location: end, length: 0))
      lastSyncedText = text
    }

    func scheduleFocus(in textView: MessageTextView, moveCaretToEnd: Bool) {
      if let window = textView.window {
        let neededFocus = window.firstResponder !== textView
        focusTextView(moveCaretToEnd: moveCaretToEnd)
        if neededFocus {
          // 直前に PaletteCard が @FocusState を nil へ落とした反映が同一フレーム末尾で走る場合に備え、
          // 次 tick でも外れていれば first responder のみ取り戻す。
          DispatchQueue.main.async { [weak self] in
            self?.focusTextView(moveCaretToEnd: false)
          }
        }
      } else {
        DispatchQueue.main.async { [weak self] in
          self?.focusTextView(moveCaretToEnd: moveCaretToEnd)
        }
      }
    }

    func focusTextView(moveCaretToEnd: Bool) {
      guard let textView, let window = textView.window else { return }
      if window.firstResponder !== textView {
        window.makeFirstResponder(textView)
      }
      if moveCaretToEnd {
        let end = (textView.string as NSString).length
        textView.setSelectedRange(NSRange(location: end, length: 0))
      }
    }
  }
}
