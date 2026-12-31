import AppKit
import SwiftUI
import os

struct EditorTextField: NSViewRepresentable {
  let text: String
  let placeholder: String
  var accessibilityName: String?
  let font: NSFont
  let placeholderColor: NSColor
  var initialSelection: NSRange?
  var wantsFocus = false
  var requestDidApply: () -> Void = {}
  var onTextChange: (String) -> Void = { _ in }
  var onFocusChange: (Bool) -> Void = { _ in }
  var onReturn: (_ shift: Bool) -> Void = { _ in }
  var onEscape: (_ isRepeat: Bool) -> Void = { _ in }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> Field {
    let field = Field()
    field.coordinator = context.coordinator
    context.coordinator.field = field
    return field
  }

  func updateNSView(_ field: Field, context: Context) {
    context.coordinator.view = self
    field.font = font
    field.placeholderAttributedString = NSAttributedString(
      string: placeholder, attributes: [.font: font, .foregroundColor: placeholderColor])
    field.setAccessibilityLabel(accessibilityName ?? placeholder)
    context.environment.editorFieldFocusTarget?.field = field
    if field.stringValue != text, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
      field.stringValue = text
      context.coordinator.undo.removeAllActions()
    }
    if wantsFocus { context.coordinator.scheduleFocusRequest() }
  }

  @MainActor
  final class Coordinator: NSObject {
    var view: EditorTextField?
    weak var field: Field?
    let undo = UndoManager()
    private var focusScheduled = false
    private var undoObservers: [NSObjectProtocol] = []

    override init() {
      super.init()
      let center = NotificationCenter.default
      let report: @Sendable (Notification) -> Void = { [weak self] _ in
        MainActor.assumeIsolated { self?.field?.reportText() }
      }
      undoObservers = [NSNotification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange]
        .map { center.addObserver(forName: $0, object: undo, queue: nil, using: report) }
    }

    deinit {
      undoObservers.forEach(NotificationCenter.default.removeObserver)
    }

    func scheduleFocusRequest() {
      guard !focusScheduled else { return }
      focusScheduled = true
      RunLoop.main.perform { [weak self] in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.focusScheduled = false
          self.applyFocusRequest()
        }
      }
    }

    func applyFocusRequest() {
      guard let view, view.wantsFocus, let field, let window = field.window else { return }
      if let editor = field.currentEditor() {
        editor.selectAll(nil)
      } else if !window.makeFirstResponder(field) {
        Log.editor.warning("the text field could not become first responder")
      }
      view.requestDidApply()
    }
  }

  final class Field: NSTextField, NSTextViewDelegate {
    var coordinator: Coordinator?

    init() {
      super.init(frame: .zero)
      isBordered = false
      isBezeled = false
      drawsBackground = false
      focusRingType = .none
      textColor = Theme.Color.textPrimary
      lineBreakMode = .byClipping
      usesSingleLineMode = true
      cell?.isScrollable = true
      cell?.wraps = false
      setContentHuggingPriority(.defaultLow, for: .horizontal)
      setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError("not supported") }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window != nil { coordinator?.scheduleFocusRequest() }
    }

    override func becomeFirstResponder() -> Bool {
      let became = super.becomeFirstResponder()
      if became {
        let editor = currentEditor() as? NSTextView
        editor?.insertionPointColor = Theme.Color.accentPrimary
        if let selection = coordinator?.view?.initialSelection { editor?.selectedRange = selection }
        coordinator?.view?.onFocusChange(true)
      }
      return became
    }

    override func textDidEndEditing(_ notification: Notification) {
      super.textDidEndEditing(notification)
      coordinator?.view?.onFocusChange(false)
    }

    override func textDidChange(_ notification: Notification) {
      super.textDidChange(notification)
      reportText()
    }

    func reportText() {
      guard let editor = currentEditor() as? NSTextView, !editor.hasMarkedText() else { return }
      coordinator?.view?.onTextChange(editor.string)
    }

    func undoManager(for view: NSTextView) -> UndoManager? { coordinator?.undo }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      switch selector {
      case #selector(NSResponder.insertNewline(_:)):
        let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
        coordinator?.view?.onReturn(shift)
        return true
      case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
        return true
      case #selector(NSResponder.cancelOperation(_:)):
        guard !textView.hasMarkedText() else { return false }
        coordinator?.view?.onEscape(NSApp.currentEvent?.isARepeat == true)
        return true
      default:
        return false
      }
    }
  }
}
