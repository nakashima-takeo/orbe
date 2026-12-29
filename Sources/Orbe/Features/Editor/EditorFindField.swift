import SwiftUI

@MainActor @Observable final class EditorFindField {
  private(set) var model: SearchBarModel?
  private(set) var focusRequested = false

  var isFocused: Bool { model?.focused == true }

  func open() -> SearchBarModel {
    let model = SearchBarModel()
    self.model = model
    return model
  }

  func close() {
    model = nil
    focusRequested = false
  }

  func requestFocus() {
    focusRequested = true
  }

  func focusRequestDidApply() {
    focusRequested = false
  }
}

struct EditorBarFindField: View {
  @Bindable var model: SearchBarModel
  var wantsFocus = false
  var focusRequestDidApply: () -> Void = {}
  @Environment(\.localization) private var l10n

  var body: some View {
    HStack(spacing: EditorBarRoot.spacing) {
      EditorBarSeparator()
      EditorFieldFrame(height: Theme.Layout.editorBarFind, isFocused: model.focused) {
        EditorTextField(
          text: model.needle, placeholder: l10n.string(.editorFindPlaceholder),
          font: Theme.Typography.editorBarFind, placeholderColor: Theme.Color.editorMuted,
          wantsFocus: wantsFocus, requestDidApply: focusRequestDidApply,
          onTextChange: { model.needle = $0 }, onFocusChange: { model.focused = $0 },
          onReturn: { shift in shift ? model.onPrev?() : model.onNext?() },
          onEscape: { _ in model.onClose?() })
      } accessory: {
        if let count = model.countText(l10n) {
          Text(count)
            .font(Font.theme.editorBarFindCount)
            .foregroundStyle(model.countIsNoMatch ? Color.theme.danger : Color.theme.editorMuted)
            .lineLimit(1)
            .fixedSize()
            .padding(.trailing, Theme.Layout.editorBarFindCountTrailing)
        }
      }
      .frame(
        minWidth: Theme.Layout.editorBarFindMinWidth, idealWidth: Theme.Layout.editorBarFindWidth,
        maxWidth: Theme.Layout.editorBarFindWidth)
    }
    .onChange(of: model.needle) { model.onNeedleChange?(model.needle) }
    .editorBarPart(grows: .findField)
  }
}
