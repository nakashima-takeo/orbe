import AppKit
import SwiftUI

/// コミット一覧の列を SwiftUI に載せる共通の器。1 分ごとに相対時刻を描き直し、言語変更も同期する。
/// Changes のグラフタブと PR のコミットタブで共用する。
struct CommitListHost: View {
  let list: RowList<CommitListSource>
  let model: CommitTreeModel
  @Environment(\.chromeFontResolver) private var fontResolver
  @Environment(\.localization) private var l10n

  var body: some View {
    TimelineView(.everyMinute) { timeline in
      RowListHost(
        list: list,
        rowsVersion: Self.combinedVersion(rowsVersion: model.rowsVersion, now: timeline.date),
        selection: model.selection,
        revealVersion: model.revealVersion,
        emoji: fontResolver.emojiFont,
        wantsFocus: model.wantsFocus)
    }
    .onChange(of: l10n.language, initial: true) { _, language in
      guard list.list.source.language != language else { return }
      list.list.source.language = language
      list.list.reloadRows()
    }
  }

  private static func combinedVersion(rowsVersion: Int, now: Date) -> Int {
    var hasher = Hasher()
    hasher.combine(rowsVersion)
    hasher.combine(Int(now.timeIntervalSinceReferenceDate / 60))
    return hasher.finalize()
  }
}
