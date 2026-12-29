import AppKit
import SwiftUI

struct SearchResultsList: View {
  let search: ProjectSearch
  let results: RowList<SearchResultsSource>
  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    RowListHost(
      list: results, rowsVersion: search.rowsVersion, selection: search.selection,
      emoji: fontResolver.emojiFont, wantsFocus: search.focusRequest == .results)
  }
}
