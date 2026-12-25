import SwiftUI

struct InlineInputRow: View {
  let row: FileTree.Row
  let isDirectory: Bool
  let isExpanded: Bool
  let generation: Int
  let tree: FileTree
  let shell: EditorShellModel
  @State private var wantsFocus = false
  @Environment(\.colorScheme) private var scheme
  @Environment(\.localization) private var l10n

  var body: some View {
    HStack(spacing: 0) {
      TreeGuides(depth: row.depth, accent: false, ink: EditorInk(scheme))
      TreeTwistie(open: isDirectory ? isExpanded : nil)
      icon.padding(
        .trailing, Theme.Layout.editorTreeIconGap - Theme.Layout.editorInlineInputPadX)
      field
      if let badge = row.badge {
        TreeBadgeLabel(badge: badge)
          .padding(.leading, Theme.Layout.editorInlineInputBadgeGap)
      }
    }
    .padding(.leading, Theme.Layout.editorTreeRowLeading)
    .padding(.trailing, Theme.Layout.editorTreeRowTrailing)
    .frame(height: Theme.Layout.editorRow)
    .onAppear { wantsFocus = shell.inlineInputMayTakeFocus() }
  }

  @ViewBuilder private var icon: some View {
    if isDirectory {
      FolderIconView(name: row.name, isOpen: isExpanded)
    } else {
      FileIconView(name: row.name)
    }
  }

  private var field: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Layout.editorInlineInputRadius)
    return EditorTextField(
      text: tree.input?.name ?? "", placeholder: "", accessibilityName: l10n.string(name),
      font: Theme.Typography.editorTreeRow, placeholderColor: Theme.Color.editorMuted,
      initialSelection: tree.input?.initialSelection,
      wantsFocus: wantsFocus, requestDidApply: { wantsFocus = false },
      onTextChange: tree.setInputName, onFocusChange: focusDidChange,
      onReturn: { _ in tree.commitInput() },
      onEscape: { _ in tree.cancelInput(generation) }
    )
    .padding(.horizontal, Theme.Layout.editorInlineInputPadX)
    .frame(maxWidth: .infinity)
    .frame(height: Theme.Layout.editorInlineInput)
    .background(shape.fill(Color.theme.bgBase))
    .overlay {
      shape.strokeBorder(
        Color.theme.accentPrimary, lineWidth: Theme.Layout.editorInlineInputStroke
      )
      .allowsHitTesting(false)
    }
  }

  private var name: L10nKey {
    if tree.input?.renamedPath != nil { return .editorMenuRename }
    return isDirectory ? .editorNewFolder : .editorNewFile
  }

  private func focusDidChange(_ focused: Bool) {
    if focused {
      tree.explorerFocus = .input(generation: generation)
    } else if tree.explorerFocus == .input(generation: generation) {
      tree.explorerFocus = nil
      shell.inlineInputLostFocus(generation)
    }
  }
}
