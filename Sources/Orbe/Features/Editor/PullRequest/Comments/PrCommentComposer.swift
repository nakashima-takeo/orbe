import AppKit
import OrbeEditorCore

@MainActor
final class PrCommentComposer {
  let field: ZoneTextField
  var original: String? {
    didSet { if original != oldValue { shapeDidChange() } }
  }
  var onTextChange: (PrCommentComposer) -> Void = { _ in }
  var onFocus: (PrCommentComposer, Bool) -> Void = { _, _ in }
  var onSubmit: (PrCommentComposer) -> Void = { _ in }
  var onShapeChange: () -> Void = {}
  private(set) var isPrimary = false
  private var shape: Shape
  private var isSettingText = false

  private struct Shape: Equatable {
    let lines: Int
    let empty: Bool
    let canSubmit: Bool
  }

  init(fieldID: String, text: String = "", original: String? = nil, style: ZoneTextField.Style) {
    field = ZoneTextField(id: fieldID, text: text, style: style)
    self.original = original
    shape = Shape(
      lines: field.lineCount, empty: text.isEmpty,
      canSubmit: Self.canSubmit(text, original: original))
    field.didChange = { [weak self] _ in
      guard let self else { return }
      if !isSettingText { onTextChange(self) }
      shapeDidChange()
    }
    field.didChangePrimary = { [weak self] _, primary in
      guard let self else { return }
      isPrimary = primary
      onFocus(self, primary)
    }
    field.didSubmit = { [weak self] _ in
      guard let self else { return }
      onSubmit(self)
    }
  }

  var text: String { field.string }

  var hasText: Bool { PullRequestState.hasText(text) }

  var canSubmit: Bool { Self.canSubmit(text, original: original) }

  private static func canSubmit(_ text: String, original: String?) -> Bool {
    guard PullRequestState.hasText(text) else { return false }
    guard let original else { return true }
    return !original.utf16.elementsEqual(text.utf16)
  }

  func setText(_ text: String, on surface: (any TextSurface)?) {
    guard field.string != text else { return }
    isSettingText = true
    defer { isSettingText = false }
    if let surface {
      surface.replaceText(of: field, with: text)
    } else {
      field.apply([
        TextEdit(range: NSRange(location: 0, length: field.text.length), replacement: text)
      ])
    }
  }

  private func shapeDidChange() {
    let next = Shape(lines: field.lineCount, empty: field.string.isEmpty, canSubmit: canSubmit)
    guard next != shape else { return }
    shape = next
    onShapeChange()
  }
}
