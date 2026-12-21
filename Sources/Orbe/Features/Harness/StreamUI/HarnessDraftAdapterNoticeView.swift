import SwiftUI

/// 0 ターン目ドラフトのフッター帯下に、選択中の CLI が未導入または設定エラーのときだけ示す 1 行案内。
struct HarnessDraftAdapterNoticeView: View {
  let model: HarnessStreamModel

  @Environment(\.localization) private var localization

  var body: some View {
    if let problem = model.draftPresentation?.selectedAdapterProblem {
      HStack(spacing: Theme.Space.step) {
        MarkGlyph(kind: .warning, width: 11, color: Color.theme.conflict)
        Text(verbatim: problem.localizedMessage(localization.language))
          .font(Font.theme.harnessDraftNotice)
          .foregroundStyle(Color.theme.textSecondary)
          .lineLimit(1)
          .truncationMode(.tail)
        Button {
          model.actions.onOpenAdapterSettings(problem.focusKind)
        } label: {
          Text(localization.string(.harnessActionConfigureAdapter))
            .font(Font.theme.harnessDraftNotice)
            .foregroundStyle(Color.theme.accentBright)
        }
        .buttonStyle(.plain)
        .fixedSize()
      }
      .frame(maxWidth: Theme.Layout.harnessStreamMaxWidth)
      .padding(.top, Theme.Layout.harnessDraftNoticeTopGap)
      .padding(.horizontal, Theme.Layout.harnessStreamPadX)
    }
  }
}
