import AppKit
import SwiftUI

struct OverlayTextEditor: NSViewRepresentable {
  @Binding var text: String
  let placeholder: String
  let accessibilityLabel: String
  let metrics: MessageTextView.Metrics
  let minHeight: CGFloat
  let maxLines: Int
  let placeholderColor: NSColor
  let focusToken: Int
  var documentKey = ""
  var syncRevision = 0
  var allowsNewlines = true
  var onCommit: (() -> Void)?
  var onTextView: (MessageTextView) -> Void = { _ in }
  var onFocusChange: (Bool) -> Void = { _ in }
  let onEscape: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    let textView = MessageTextView(metrics: metrics)
    context.coordinator.textView = textView
    onTextView(textView)
    textView.delegate = context.coordinator
    textView.allowsNewlines = allowsNewlines
    textView.smartInsertDeleteEnabled = false
    textView.isAutomaticSpellingCorrectionEnabled = false
    textView.isGrammarCheckingEnabled = false
    textView.isAutomaticTextCompletionEnabled = false
    textView.inlinePredictionType = .no
    textView.mathExpressionCompletionType = .no
    textView.writingToolsBehavior = .none
    textView.placeholderColor = placeholderColor
    textView.placeholder = placeholder
    wireTextViewCallbacks(textView, coordinator: context.coordinator)
    textView.setAccessibilityLabel(accessibilityLabel)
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

    let switchedDocument = coordinator.lastDocumentKey != documentKey
    let revised = coordinator.lastSyncRevision != syncRevision
    let externalTextChanged = text != coordinator.lastSyncedText
    if switchedDocument || revised || externalTextChanged {
      coordinator.lastDocumentKey = documentKey
      coordinator.lastSyncRevision = syncRevision
      coordinator.syncFromModel(text, in: textView)
    } else if textView.string != text, !textView.hasMarkedText() {
      coordinator.syncFromModel(text, in: textView)
    }

    if coordinator.lastFocusToken != focusToken {
      coordinator.lastFocusToken = focusToken
      let moveCaretToEnd = switchedDocument || revised
      coordinator.scheduleFocus(in: textView, moveCaretToEnd: moveCaretToEnd)
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context)
    -> CGSize?
  {
    let width = proposal.width ?? scroll.frame.width
    guard let textView = scroll.documentView as? MessageTextView else { return nil }
    let fitted = textView.fittingHeight(width: width, maxLines: maxLines)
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
    if onCommit != nil {
      textView.onCommit = { [weak coordinator] in
        coordinator?.editor.onCommit?()
      }
    }
    textView.onEscape = { [weak coordinator] in
      coordinator?.editor.onEscape()
    }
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
    var editor: OverlayTextEditor
    weak var textView: MessageTextView?
    var lastFocusToken: Int
    var lastDocumentKey: String
    var lastSyncRevision: Int
    var lastSyncedText: String
    var isSyncing = false
    var isUpdatingView = false
    private let undo = UndoManager()

    init(_ editor: OverlayTextEditor) {
      self.editor = editor
      self.lastFocusToken = editor.focusToken
      self.lastDocumentKey = editor.documentKey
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
