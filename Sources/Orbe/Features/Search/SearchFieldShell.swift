import SwiftUI

/// 検索バーの枠。固定幅・件数・ガラス面・焦点の枠を持ち、入力欄は使う側が渡す。
/// 地はガラス面＋1px の枠＋radius md。入力中は外枠 2px の accent.focus リングで焦点を示す。
struct SearchFieldShell<Field: View>: View {
  let model: SearchBarModel
  let translucency: ChromeTranslucency
  let localization: LocalizationStore
  @ViewBuilder let field: () -> Field

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.step) {
      // 入力欄は残り幅を埋める flex。件数が出るとその自然幅ぶん入力欄が縮むだけで、コンテナ幅は一定。
      field()
        .frame(maxWidth: .infinity)
      if let countText = model.countText(localization) {
        Text(countText)
          .font(Font.theme.captionDigit)
          .foregroundStyle(model.countIsNoMatch ? Color.theme.danger : Color.theme.textMuted)
          .fixedSize()
      }
    }
    // コンテナを固定幅にし、件数の有無・桁数で窓の外形が変わらないようにする（VS Code find widget 方式）。
    .frame(width: SearchField.fieldWidth)
    .padding(.horizontal, Theme.Space.step)
    .padding(.vertical, Theme.Space.step)
    // 本文の上に浮くバーなのでガラス面（popup）で背後を鎮める（bgSunken は半透明トークンで沈まない）。
    // blur=ON か不透明時のみ withinWindow ブラーで背後を鎮め、透過かつ blur=OFF は素通し半透明。
    // surface tint は effectiveOpacity でスケールし、背後の面・chrome と veil 濃度を揃える（均一ガラス）。
    .background {
      ZStack {
        if !translucency.translucent || translucency.blur {
          VisualEffectView(material: .menu)
        }
        Color(nsColor: Theme.Glass.surface(.popup)).opacity(translucency.effectiveOpacity)
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.md)
        .strokeBorder(
          Color(nsColor: Theme.Glass.border(.popup)), lineWidth: Theme.Stroke.hairline)
    )
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.md)
        .strokeBorder(
          Color.theme.accentFocus, lineWidth: model.typing ? Theme.Stroke.focusRing : 0)
    )
  }
}
