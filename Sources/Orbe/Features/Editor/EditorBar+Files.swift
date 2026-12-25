import SwiftUI

extension EditorBarRoot {
  @ViewBuilder var filesMiddle: some View {
    if let model = findField.model {
      EditorBarFindField(
        model: model, wantsFocus: findField.focusRequested,
        focusRequestDidApply: findField.focusRequestDidApply)
    }
  }

  @ViewBuilder var filesTrailing: some View {
    if case .file(let file) = shell.currentItem, let action = file.action {
      EditorFileActionButton(action: action) { shell.performFileAction(action) }
    }
  }
}

struct EditorFileActionButton: View {
  let action: EditorShellModel.FileAction
  let perform: () -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    ViewThatFits(in: .horizontal) {
      chip(showsTitle: true)
      chip(showsTitle: false)
    }
    .padding(.leading, Theme.Layout.editorBarActionLead)
    .editorBarPart(.trailing, grows: .actionDetail)
  }

  private func chip(showsTitle: Bool) -> some View {
    EditorBarChip(
      style: .filled, help: title, action: perform,
      content: {
        EditorGlyphView(
          glyph: glyph, size: Theme.Layout.editorBranchGlyph, color: Color.theme.textPrimary)
        if showsTitle { Text(title) }
      }
    )
    .fixedSize()
  }

  private var glyph: EditorGlyphs.Glyph {
    switch action {
    case .show(.code): EditorGlyphs.codeForm
    case .show(.rendered): EditorGlyphs.renderedForm
    case .openInBrowser: EditorGlyphs.openExternal
    }
  }

  private var title: String {
    switch action {
    case .show(.code): l10n.string(.editorBarShowCode)
    case .show(.rendered): l10n.string(.editorBarShowRendered)
    case .openInBrowser(saves: false): l10n.string(.editorBarOpenInBrowser)
    case .openInBrowser(saves: true): l10n.string(.editorBarSaveAndOpenInBrowser)
    }
  }
}
