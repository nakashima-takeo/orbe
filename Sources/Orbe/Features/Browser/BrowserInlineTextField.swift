import AppKit
import SwiftUI

/// ブラウザクローム内の入力欄（ツールバー URL 欄・新タブ入力欄・ページ内検索欄・Console 評価欄・ポップオーバー内フォーム・JS `prompt` 入力欄）で共有するインライン `NSTextField` ラッパー。
/// - `becomeFirstResponder()` 時点でフォーカス通知と明示終了フラグのリセットを行い、文字入力前の強調表示と常駐欄の未編集再フォーカス後 `onBlur` を保つ。
/// - 日本語 IME 変換中（`hasMarkedText()`）は Enter / Esc を握って IME 変換を保護する。
/// - 非同期フォーカス直前に `canFocus()`・`window != nil`・可視性を検証し、非表示・閉鎖後のゴースト焦点を防ぐ。
struct BrowserInlineTextField: NSViewRepresentable {
  @Binding var text: String
  let placeholder: String
  var font: NSFont = Theme.Typography.browserURL
  var focusToken = 0
  var selectAllOnFocus = true
  var clearOnCommit = false
  var ignoresKeyRepeatOnCommit = true
  var canFocus: () -> Bool = { true }
  var onFocusChange: ((Bool) -> Void)?
  var onCommit: (String) -> Bool
  var onShiftCommit: ((String) -> Bool)?
  var onCancel: () -> Void
  var onBlur: () -> Void = {}

  func makeNSView(context: Context) -> NSTextField {
    let field = InlineTextField(string: text)
    field.font = font
    field.textColor = Theme.Color.textPrimary
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.usesSingleLineMode = true
    field.lineBreakMode = .byClipping
    field.cell?.isScrollable = true
    field.placeholderString = placeholder
    field.delegate = context.coordinator
    let coordinator = context.coordinator
    coordinator.field = field
    field.onBecomeFirstResponder = { [weak coordinator] in
      coordinator?.handleFocusAcquired()
    }
    field.undoManagerProvider = { [weak coordinator] in
      coordinator?.undo
    }
    return field
  }

  func updateNSView(_ nsView: NSTextField, context: Context) {
    let coordinator = context.coordinator
    coordinator.field = nsView
    coordinator.onTextChange = { text = $0 }
    coordinator.clearOnCommit = clearOnCommit
    coordinator.ignoresKeyRepeatOnCommit = ignoresKeyRepeatOnCommit
    coordinator.canFocus = canFocus
    coordinator.onFocusChange = onFocusChange
    coordinator.onCommit = onCommit
    coordinator.onShiftCommit = onShiftCommit
    coordinator.onCancel = onCancel
    coordinator.onBlur = onBlur
    nsView.placeholderString = placeholder
    if nsView.font != font { nsView.font = font }

    let isEditingNow =
      nsView.window?.firstResponder != nil
      && nsView.window?.firstResponder === nsView.currentEditor()
    let tokenChanged = coordinator.lastFocusToken != focusToken

    if tokenChanged {
      coordinator.lastFocusToken = focusToken
      if focusToken > 0 {
        if !isEditingNow && nsView.stringValue != text {
          applyExternalText(text, to: nsView, undo: coordinator.undo)
        }
        scheduleFocus(on: nsView, coordinator: coordinator, requestedToken: focusToken)
        return
      }
    }

    if !isEditingNow && nsView.stringValue != text {
      applyExternalText(text, to: nsView, undo: coordinator.undo)
    }
  }

  private func applyExternalText(_ value: String, to field: NSTextField, undo: UndoManager) {
    (field.currentEditor() as? NSTextView)?.breakUndoCoalescing()
    field.stringValue = value
    undo.removeAllActions()
  }

  private func scheduleFocus(
    on nsView: NSTextField, coordinator: Coordinator, requestedToken: Int
  ) {
    let selectAll = selectAllOnFocus
    DispatchQueue.main.async {
      guard coordinator.lastFocusToken == requestedToken,
        coordinator.canFocus(),
        let window = nsView.window,
        !nsView.isHiddenOrHasHiddenAncestor
      else { return }
      let editingNow =
        window.firstResponder != nil && window.firstResponder === nsView.currentEditor()
      if editingNow {
        if selectAll {
          (window.firstResponder as? NSTextView)?.selectAll(nil)
        }
        return
      }
      if window.makeFirstResponder(nsView), selectAll {
        (window.firstResponder as? NSTextView)?.selectAll(nil)
      }
    }
  }

  func makeCoordinator() -> Coordinator {
    let coordinator = Coordinator(
      onTextChange: { text = $0 },
      canFocus: canFocus,
      onFocusChange: onFocusChange,
      onCommit: onCommit,
      onShiftCommit: onShiftCommit,
      onCancel: onCancel,
      onBlur: onBlur)
    coordinator.clearOnCommit = clearOnCommit
    coordinator.ignoresKeyRepeatOnCommit = ignoresKeyRepeatOnCommit
    return coordinator
  }

  @MainActor
  final class Coordinator: NSObject, NSTextFieldDelegate {
    let undo = UndoManager()
    weak var field: NSTextField?
    var onTextChange: (String) -> Void
    var clearOnCommit = false
    var ignoresKeyRepeatOnCommit = true
    var canFocus: () -> Bool
    var onFocusChange: ((Bool) -> Void)?
    var onCommit: (String) -> Bool
    var onShiftCommit: ((String) -> Bool)?
    var onCancel: () -> Void
    var onBlur: () -> Void
    var lastFocusToken = 0
    private var isFocused = false
    private var endedExplicitly = false
    private var undoObservers: [NSObjectProtocol] = []

    init(
      onTextChange: @escaping (String) -> Void,
      canFocus: @escaping () -> Bool,
      onFocusChange: ((Bool) -> Void)?,
      onCommit: @escaping (String) -> Bool,
      onShiftCommit: ((String) -> Bool)?,
      onCancel: @escaping () -> Void,
      onBlur: @escaping () -> Void
    ) {
      self.onTextChange = onTextChange
      self.canFocus = canFocus
      self.onFocusChange = onFocusChange
      self.onCommit = onCommit
      self.onShiftCommit = onShiftCommit
      self.onCancel = onCancel
      self.onBlur = onBlur
      super.init()
      let center = NotificationCenter.default
      let report: @Sendable (Notification) -> Void = { [weak self] _ in
        MainActor.assumeIsolated { self?.syncTextAfterUndoRedo() }
      }
      undoObservers = [NSNotification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange]
        .map { center.addObserver(forName: $0, object: undo, queue: nil, using: report) }
    }

    deinit {
      undoObservers.forEach(NotificationCenter.default.removeObserver)
    }

    func handleFocusAcquired() {
      endedExplicitly = false
      guard !isFocused else { return }
      isFocused = true
      onFocusChange?(true)
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
      handleFocusAcquired()
    }

    func controlTextDidChange(_ obj: Notification) {
      guard let field = obj.object as? NSTextField else { return }
      if let editor = field.currentEditor() as? NSTextView {
        guard !editor.hasMarkedText() else { return }
        onTextChange(editor.string)
      } else {
        onTextChange(field.stringValue)
      }
    }

    private func syncTextAfterUndoRedo() {
      guard let field, let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText()
      else { return }
      onTextChange(editor.string)
    }

    func control(
      _ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector
    ) -> Bool {
      if commandSelector == #selector(NSResponder.insertTab(_:))
        || commandSelector == #selector(NSResponder.insertBacktab(_:))
      {
        return true
      }
      if textView.hasMarkedText() {
        return commandSelector == #selector(NSResponder.insertNewline(_:))
          || commandSelector == #selector(NSResponder.cancelOperation(_:))
      }
      let isKeyRepeat = NSApp.currentEvent.map { $0.type == .keyDown && $0.isARepeat } ?? false
      if commandSelector == #selector(NSResponder.insertNewline(_:)) {
        if ignoresKeyRepeatOnCommit && isKeyRepeat {
          return true
        }
        handleCommit(control: control, textView: textView)
        return true
      }
      if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
        if isKeyRepeat {
          return true
        }
        endedExplicitly = true
        onCancel()
        return true
      }
      return false
    }

    private func handleCommit(control: NSControl, textView: NSTextView) {
      endedExplicitly = true
      let isShift = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
      let accepted =
        if isShift, let onShiftCommit {
          onShiftCommit(control.stringValue)
        } else {
          onCommit(control.stringValue)
        }
      if accepted && clearOnCommit {
        textView.breakUndoCoalescing()
        control.stringValue = ""
        textView.string = ""
        undo.removeAllActions()
        onTextChange("")
        endedExplicitly = false
      } else if !accepted {
        endedExplicitly = false
      }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
      if isFocused {
        isFocused = false
        onFocusChange?(false)
      }
      guard !endedExplicitly else { return }
      onBlur()
    }
  }
}

private final class InlineTextField: NSTextField, NSTextViewDelegate {
  var onBecomeFirstResponder: (() -> Void)?
  var undoManagerProvider: (() -> UndoManager?)?

  override func becomeFirstResponder() -> Bool {
    guard super.becomeFirstResponder() else { return false }
    onBecomeFirstResponder?()
    return true
  }

  func undoManager(for view: NSTextView) -> UndoManager? {
    undoManagerProvider?()
  }
}
