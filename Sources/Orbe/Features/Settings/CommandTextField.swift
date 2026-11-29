import AppKit
import SwiftUI

/// 1 行コマンド編集用の自動折り返し入力欄（`MessageTextView` ベース）。
/// 最大 4 行まで伸長し、それを超えると内部スクロールへ移る。`allowsNewlines = false`・自動置換無効で、
/// `focusToken` と `activeTabKey` を監視してフォーカス維持とタブ切替時のキャレット末尾配置を担う。
struct CommandTextField: NSViewRepresentable {
  @Binding var text: String
  let placeholder: String
  let focusToken: Int
  let activeTabKey: String
  var syncRevision = 0
  let onFocusChange: (Bool) -> Void
  let onCommit: () -> Void
  let onEscape: () -> Void

  static let maxLines = 4
  static let metrics = MessageTextView.Metrics(
    font: Theme.Typography.code, height: 20, lineHeight: 20, leading: 0, trailing: 0)

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    let textView = MessageTextView(metrics: Self.metrics)
    context.coordinator.textView = textView
    textView.delegate = context.coordinator
    textView.allowsNewlines = false
    textView.smartInsertDeleteEnabled = false
    textView.isAutomaticSpellingCorrectionEnabled = false
    textView.isGrammarCheckingEnabled = false
    textView.isAutomaticTextCompletionEnabled = false
    textView.inlinePredictionType = .no
    textView.mathExpressionCompletionType = .no
    textView.writingToolsBehavior = .none
    textView.placeholderColor = Theme.Color.textMuted
    textView.placeholder = placeholder
    textView.onFocus = { [weak coordinator = context.coordinator] focused in
      guard let coordinator else { return }
      if coordinator.isUpdatingView {
        DispatchQueue.main.async { [weak coordinator] in
          coordinator?.field.onFocusChange(focused)
        }
      } else {
        coordinator.field.onFocusChange(focused)
      }
    }
    textView.onWindow = { [weak coordinator = context.coordinator] in
      coordinator?.focusTextView(moveCaretToEnd: true)
    }
    textView.onCommit = { [weak coordinator = context.coordinator] in
      coordinator?.field.onCommit()
    }
    textView.onEscape = { [weak coordinator = context.coordinator] in
      coordinator?.field.onEscape()
    }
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
    coordinator.field = self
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
      if let window = textView.window {
        let neededFocus = window.firstResponder !== textView
        coordinator.focusTextView(moveCaretToEnd: moveCaretToEnd)
        if neededFocus {
          // 直前に PaletteCard が @FocusState を nil へ落とした反映が同一フレーム末尾で走る場合に備え、
          // 次 tick でも外れていれば first responder のみ取り戻す。
          DispatchQueue.main.async { [weak coordinator] in
            coordinator?.focusTextView(moveCaretToEnd: false)
          }
        }
      } else {
        DispatchQueue.main.async { [weak coordinator] in
          coordinator?.focusTextView(moveCaretToEnd: moveCaretToEnd)
        }
      }
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context)
    -> CGSize?
  {
    let width = proposal.width ?? scroll.frame.width
    guard let textView = scroll.documentView as? MessageTextView else { return nil }
    return CGSize(
      width: width, height: textView.fittingHeight(width: width, maxLines: Self.maxLines))
  }

  @MainActor
  final class Coordinator: NSObject, NSTextViewDelegate {
    var field: CommandTextField
    weak var textView: MessageTextView?
    var lastFocusToken: Int
    var lastActiveTabKey: String
    var lastSyncRevision: Int
    var lastSyncedText: String
    var isSyncing = false
    var isUpdatingView = false
    private let undo = UndoManager()

    init(_ field: CommandTextField) {
      self.field = field
      self.lastFocusToken = field.focusToken
      self.lastActiveTabKey = field.activeTabKey
      self.lastSyncRevision = field.syncRevision
      self.lastSyncedText = field.text
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undo }

    func textDidChange(_ notification: Notification) {
      guard !isSyncing, let textView = notification.object as? NSTextView else { return }
      lastSyncedText = textView.string
      if field.text != textView.string {
        field.text = textView.string
      }
    }

    /// モデル側の文字列で入力欄を置き換える。同期中は `textDidChange` からの書き戻しを遮断し、
    /// IME 変換中であっても変換中テキストを破棄して新タブ・リセット後の文字列へ確実に揃える。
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
