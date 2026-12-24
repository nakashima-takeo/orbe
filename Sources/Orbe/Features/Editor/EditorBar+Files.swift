import SwiftUI

/// Files の画面の、上のバーの部品。部品ごとに寄せる側と譲る順を名乗る（→ `editorBarPart`）。
extension EditorBarRoot {
  /// 今の項目の後ろに、左寄せで並ぶ部品——ファイル内検索の欄（出している間だけ）。
  @ViewBuilder var filesMiddle: some View {
    if let model = findField.model {
      EditorBarFindField(
        model: model, wantsFocus: findField.focusRequested,
        focusRequestDidApply: findField.focusRequestDidApply)
    }
  }

  /// 右端に並ぶ部品——今の文書への操作のボタン（操作の在る種類の文書のとき）。
  @ViewBuilder var filesTrailing: some View {
    if case .file(let file) = shell.currentItem, let action = file.action {
      EditorFileActionButton(action: action) { shell.performFileAction(action) }
    }
  }
}

/// 右端の、今の文書への操作のボタン（地つきの札）。押すと起きることを名乗る——見せ方の切り替えなら替わる先（整形表示の間は「コード表示」、
/// コード表示の間は「整形表示」）、HTML なら「ブラウザで開く」（未保存の間は「保存してブラウザで開く」）。幅が無ければ名前を落とし、
/// アイコンだけになる。左に 12 の余白（案内との間）を持つ。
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
