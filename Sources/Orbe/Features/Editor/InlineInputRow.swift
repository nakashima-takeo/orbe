import SwiftUI

/// 行内入力の行。元の行（新しく作る行では汎用）のアイコンの右に accent の枠の入力欄を置き、右端に元の行の git の状態の字を
/// 残す。字の左端はほかの行の名前とそろう。現れたらフォーカスを取り（窓か面が持っているとき）、Enter で確定、Esc で取り消す。
/// 名前はツリーの状態に束ねる——容器が行を捨てて作り直しても打ちかけは残り、入力の終わりは view の寿命ではなく状態が
/// 落ちること。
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

  /// 入力欄の読み上げの名前。
  private var name: L10nKey {
    if tree.input?.renamedPath != nil { return .editorMenuRename }
    return isDirectory ? .editorNewFolder : .editorNewFile
  }

  /// フォーカスの出入りをツリーへ写し、抜けたら面に知らせる。
  private func focusDidChange(_ focused: Bool) {
    if focused {
      tree.explorerFocus = .input(generation: generation)
    } else if tree.explorerFocus == .input(generation: generation) {
      tree.explorerFocus = nil
      shell.inlineInputLostFocus(generation)
    }
  }
}
