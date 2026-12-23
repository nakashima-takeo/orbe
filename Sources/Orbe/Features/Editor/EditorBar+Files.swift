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

  /// 右端に並ぶ部品——見せ方のボタン（今の文書を整形できるとき）。
  @ViewBuilder var filesTrailing: some View {
    if case .file(let file) = shell.currentItem, let form = file.form {
      EditorFormButton(form: form, select: shell.setForm)
    }
  }
}

/// 右端の見せ方のボタン（地つきの札）。押すと替わる先の見せ方を名乗る——整形表示の間は「コード表示」、コード表示の間は
/// 「整形表示」。幅が無ければ名前を落とし、アイコンだけになる。左に 12 の余白（案内との間）を持つ。
struct EditorFormButton: View {
  let form: DocumentForm
  let select: (DocumentForm) -> Void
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
      style: .filled, help: title, action: { select(target) },
      content: {
        EditorGlyphView(
          glyph: target == .code ? EditorGlyphs.codeForm : EditorGlyphs.renderedForm,
          size: Theme.Layout.editorBranchGlyph, color: Color.theme.textPrimary)
        if showsTitle { Text(title) }
      }
    )
    .fixedSize()
  }

  private var target: DocumentForm { form == .code ? .rendered : .code }

  private var title: String {
    l10n.string(target == .code ? .editorBarShowCode : .editorBarShowRendered)
  }
}
