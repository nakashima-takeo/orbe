import SwiftUI

/// 「未解決のスレッド」の区分: 見出し（数と、右端に「解決済み N」）と、未解決のスレッドの一覧（`.todo`。上 8・行の間 4）。
/// レビューのやりとりが読めるまでは出さない。相対の時刻は 1 分ごとに描き直す。
struct PrOverviewThreads: View {
  let panel: PrPanel
  let state: PullRequestState
  /// 今の diff に置けるスレッドの「表示」を押した（面が、そのファイルの差分を開いてスレッドを見せる）。
  let onReveal: (PullRequestState.UnresolvedThread) -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    if state.review != nil {
      let placements = state.placements
      VStack(alignment: .leading, spacing: 0) {
        PrOverviewSection(
          title: l10n.string(.editorPrUnresolvedThreads),
          count: placements.unresolvedThreads.count,
          note: placements.resolvedThreadCount > 0
            ? l10n.format(.editorPrResolvedThreads, placements.resolvedThreadCount) : nil)
        if !placements.unresolvedThreads.isEmpty {
          TimelineView(.everyMinute) { timeline in
            VStack(alignment: .leading, spacing: Theme.Layout.editorPrTodoGap) {
              ForEach(placements.unresolvedThreads, id: \.thread) { thread in
                PrThreadRow(thread: thread, now: timeline.date) { press(thread) }
              }
            }
          }
          .padding(.top, Theme.Layout.editorPrTodoTop)
        }
      }
    }
  }

  /// 「表示」を押した。今の diff に置ける行ならその場所を開き、置けない行なら GitHub の PR を開く（レビューのポップアップの
  /// 未送信のコメントの行と同じ決まり）。
  private func press(_ thread: PullRequestState.UnresolvedThread) {
    guard thread.isPlaceable else { return panel.openOnGitHub() }
    onReveal(thread)
  }
}

/// 未解決のスレッドの行（`.td`。最小の高さ 48・上下 6・左右 10・角丸 10・地 ink .045・間 8）: 頭文字の丸（26・地 editorGhost・
/// sans 11 semibold）、1 行目に書いた人（semibold）と本文の先頭の 1 行（sans 13・primary。収まらなければ末尾を省く）、2 行目に
/// 場所（`PrPanelText.place`。accentBright）と相対の時刻（mono 11・muted）、右に「表示」。今の diff に置けない行は弱い色。
private struct PrThreadRow: View {
  let thread: PullRequestState.UnresolvedThread
  let now: Date
  let show: () -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    let placeable = thread.isPlaceable
    HStack(spacing: Theme.Layout.editorPrTodoRowGap) {
      Text(PrCommentPicture.initials(thread.author))
        .font(Font(Theme.Typography.editorPrTodoAvatar))
        .foregroundStyle(Color.theme.textPrimary)
        .frame(width: Theme.Layout.editorPrTodoAvatar, height: Theme.Layout.editorPrTodoAvatar)
        .background(Circle().fill(Color(nsColor: Theme.Color.editorGhost)))
      VStack(alignment: .leading, spacing: Theme.Layout.editorPrTodoLineGap) {
        HStack(spacing: Theme.Layout.editorPrTodoAuthorGap) {
          if let author = thread.author {
            Text(author).font(Font(Theme.Typography.editorPrTodoAuthor)).layoutPriority(1)
          }
          Text(thread.firstLine).font(Font(Theme.Typography.editorPrTodoText))
        }
        .foregroundStyle(placeable ? Color.theme.textPrimary : Color.theme.textMuted)
        .frame(height: Theme.Layout.editorPrTodoTextLine)
        HStack(spacing: 0) {
          Text(PrPanelText.place(thread.path, thread.lines))
            .foregroundStyle(placeable ? Color.theme.accentBright : Color.theme.textMuted)
          Text(
            verbatim: " · " + ElapsedText.ago(thread.createdAt, now: now, language: l10n.language)
          )
          .foregroundStyle(Color.theme.textMuted)
        }
        .font(Font(Theme.Typography.editorPrTodoPlace))
        .frame(height: Theme.Layout.editorPrTodoPlaceLine)
      }
      .lineLimit(1)
      .truncationMode(.tail)
      .padding(.leading, Theme.Layout.editorPrTodoBodyLeading)
      .padding(.trailing, Theme.Layout.editorPrTodoBodyTrailing)
      .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
      EditorTextButton(title: l10n.string(.editorPrShowThread), style: .filled, action: show)
    }
    .padding(.vertical, Theme.Layout.editorPrTodoPadY)
    .padding(.horizontal, Theme.Layout.editorPrTodoPadX)
    .frame(
      minWidth: 0, maxWidth: .infinity, minHeight: Theme.Layout.editorPrTodoRow, alignment: .leading
    )
    .clipped()
    .background(
      RoundedRectangle(cornerRadius: Theme.Layout.editorPrTodoRadius)
        .fill(Color.theme.surfaceInk.opacity(Theme.Opacity.editorPrStatusGround))
    )
  }
}
