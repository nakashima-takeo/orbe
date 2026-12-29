import AppKit
import SwiftUI

struct ScmMessageField: NSViewRepresentable {
  let owner: ScmCommitPopup
  let placeholder: String

  static let maxLines = 10
  static let metrics = MessageTextView.Metrics(
    font: Theme.Typography.editorCommitMessage, height: Theme.Layout.editorCommitMessage,
    lineHeight: Theme.Layout.editorCommitMessageLine, leading: 0, trailing: 0)

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    let text = MessageTextView(metrics: Self.metrics)
    context.coordinator.text = text
    text.delegate = context.coordinator
    text.onWindow = { [weak coordinator = context.coordinator] in
      coordinator?.field.owner.applyFieldFocus()
    }
    text.onCommit = { [weak coordinator = context.coordinator] in
      coordinator?.field.owner.panel.commitFromMessage(andPush: false)
    }
    text.onEscape = { [weak coordinator = context.coordinator] in
      coordinator?.field.owner.close(.escape)
    }
    text.onComposition = { [weak coordinator = context.coordinator] in
      coordinator?.compositionDidChange($0)
    }
    text.setAccessibilityLabel(placeholder)
    owner.field = text
    let scroll = MessageScrollView()
    scroll.documentView = text
    scroll.drawsBackground = false
    scroll.borderType = .noBorder
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    scroll.hasHorizontalScroller = false
    text.autoresizingMask = [.width]
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.field = self
    guard let text = scroll.documentView as? MessageTextView else { return }
    owner.panel.confirmComposition = { [weak text] in text?.confirmComposition() }
    text.placeholder = placeholder
    let message = owner.panel.control.message
    if text.string != message, !text.hasMarkedText() {
      text.replaceDiscardingUndo(with: message)
    }
  }

  static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
    let panel = coordinator.field.owner.panel
    if !panel.composition.isEmpty { panel.composition = "" }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context)
    -> CGSize?
  {
    let width = proposal.width ?? scroll.frame.width
    guard let text = scroll.documentView as? MessageTextView else { return nil }
    return CGSize(width: width, height: text.fittingHeight(width: width, maxLines: Self.maxLines))
  }

  @MainActor
  final class Coordinator: NSObject, NSTextViewDelegate {
    var field: ScmMessageField
    weak var text: MessageTextView?
    private let undo = UndoManager()

    init(_ field: ScmMessageField) {
      self.field = field
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undo }

    func textDidChange(_ notification: Notification) {
      guard let text = notification.object as? NSTextView else { return }
      field.owner.panel.control.message = text.string
    }

    func compositionDidChange(_ composition: String) {
      let panel = field.owner.panel
      if panel.composition != composition { panel.composition = composition }
    }
  }
}
