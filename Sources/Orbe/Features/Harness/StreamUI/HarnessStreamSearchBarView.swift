import AppKit
import SwiftUI

/// 会話内検索のバー。枠と件数は端末の検索バーと共有し、キーは面の単一関門が裁く。
struct HarnessStreamSearchBarView: View {
  let stream: HarnessStreamModel

  @Environment(\.chromeTranslucency) private var translucency
  @Environment(\.localization) private var localization

  private static let font = Theme.Typography.body
  private static let lineHeight = ceil(NSLayoutManager().defaultLineHeight(for: font))
  private static let baseline = HarnessLineLayoutDelegate.computeBaseline(
    lineHeight: lineHeight, font: font)

  var body: some View {
    let search = stream.search
    if search.isPresented {
      SearchFieldShell(model: search.bar, translucency: translucency, localization: localization) {
        HarnessComposerTextField(
          text: search.bar.needle,
          programmaticSerial: 0,
          discardUndo: true,
          placeholder: localization.string(.searchPlaceholder),
          isEditable: true,
          maxLines: 1,
          metrics: MessageTextView.Metrics(
            font: Self.font, height: Self.lineHeight, lineHeight: Self.lineHeight, leading: 0,
            trailing: 0),
          focusCoordinator: stream.focusCoordinator,
          focusSlot: .search,
          isSingleLine: true,
          onWindowAttached: { _ in stream.handleSearchTextViewAttached() },
          onUserTextChange: { stream.updateSearchNeedle($0) },
          onCompositionChange: { _ in },
          onCommit: {},
          onKeyCommand: { _ in false }
        )
        // 欄の下端はベースラインではないので、件数と揃う位置を渡す。
        .alignmentGuide(.firstTextBaseline) { _ in Self.baseline }
      }
      .padding(.top, Theme.Layout.harnessSearchBarTopInset)
      .padding(.trailing, Theme.Layout.harnessSearchBarTrailingInset)
      .onChange(of: localization.language) { search.setNeedsSearch() }
    }
  }
}
