import AppKit
import SwiftUI

/// 本体に PR の概要を出す SwiftUI ルート（概要の host の中身。器の中の別 root なので環境は明示注入する）。worktree の今の PR
/// の答えで姿を分ける——読んでいる・中身がまだ無い間は何も出さず、open の PR が無ければ作成の入口、出せない・読みが失敗
/// したら見出しと理由（失敗なら「再読込」）、中身が読めていれば概要のページ。ページは PR の状態ごとに作り直し（PR が
/// 替わるとスクロールの位置は先頭へ戻る）、隠れている間も壊さない（差分へ行って戻っても、スクロールの位置が残る）。
/// ボタンの外を押すと面が焦点を取る。
struct PrOverviewRoot: View {
  let panel: PrPanel
  let localization: LocalizationStore
  let fontResolver: ChromeFontResolver
  /// ボタンの外を押した（pane が焦点を取る）。
  var onPress: () -> Void = {}
  /// 未解決のスレッドの、今の diff に置ける行の「表示」を押した（pane がその場所を開く）。
  var onReveal: (PullRequestState.UnresolvedThread) -> Void = { _ in }

  var body: some View {
    PrOverviewContent(panel: panel, onReveal: onReveal)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .contentShape(Rectangle())
      .onTapGesture(perform: onPress)
      .environment(\.localization, localization)
      .environment(\.chromeFontResolver, fontResolver)
  }
}

private struct PrOverviewContent: View {
  let panel: PrPanel
  let onReveal: (PullRequestState.UnresolvedThread) -> Void
  @Environment(\.localization) private var l10n

  /// 案内の一文とボタンの間。
  private static let buttonTop: CGFloat = 12

  var body: some View {
    switch panel.pullRequest.answer {
    case .reading: Color.clear
    case .noPullRequest(let creation):
      let published = creation.published != .no
      EditorMessage(
        title: l10n.string(.editorPrNone),
        lead: l10n.string(published ? .editorPrNoneLead : .editorPrPublishFirst)
      ) {
        EditorLargeButton(
          title: l10n.string(.editorPrCreate), ground: .accent, isEnabled: published,
          action: panel.createPullRequest
        )
        .padding(.top, Self.buttonTop)
      }
    case .unavailable(.failed(let failure)):
      failed(PrPanelText.unavailable(.failed(failure), l10n))
    case .unavailable(let reason):
      EditorMessage(
        title: l10n.string(.editorPrUnavailableTitle),
        lead: PrPanelText.unavailable(reason, l10n))
    case .pullRequest(let state):
      if let content = state.content {
        PrOverviewPage(panel: panel, state: state, content: content, onReveal: onReveal)
          .id(ObjectIdentifier(state))
      } else if let failure = PrPanelText.failure(of: panel, state, l10n) {
        failed(failure)
      } else {
        Color.clear
      }
    }
  }

  /// 読み込みの失敗——見出しと失敗の文に「再読込」を添える。
  private func failed(_ text: String) -> some View {
    EditorMessage(title: l10n.string(.editorPrUnavailableTitle), lead: text) {
      EditorLargeButton(title: l10n.string(.editorPrRefresh), action: panel.refresh)
        .padding(.top, Self.buttonTop)
    }
  }
}

/// 概要のページ（デザインの見本の `.ov`。余白 20 24 16 22・最大幅 940・左寄せ）: 頭の行・題・ブランチの行、開いていれば
/// 説明の全文（コメントの本文と同じ Markdown の描き方）、「状態」の表、未解決のスレッドの一覧。ページは本体の幅で組み、
/// それより広くならない——1 行に収まらない行は、行の右端で切れる（本体が狭いときも、左の列の上や本体の外へ描かない）。
private struct PrOverviewPage: View {
  let panel: PrPanel
  let state: PullRequestState
  let content: GitHubPullRequestContent
  let onReveal: (PullRequestState.UnresolvedThread) -> Void
  @Environment(\.localization) private var l10n

  private var description: PrDescription { panel.pullRequestDescription }

  var body: some View {
    ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: 0) {
        PrOverviewMeta(content: content)
        Text(content.title)
          .font(Font.theme.editorPrOverviewTitle)
          .tracking(Theme.Typography.editorPrOverviewTitleTracking)
          .lineSpacing(
            Theme.Typography.editorPrOverviewTitle.extraLeading(
              lineHeight: Theme.Typography.editorPrOverviewTitleLineHeight)
          )
          .foregroundStyle(Color.theme.textPrimary)
          .fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
          .padding(.top, 8)
        PrOverviewBranches(panel: panel, content: content)
          .padding(.top, 10)
        if panel.isDescriptionOpen, !description.isEmpty(content.body) {
          PrMarkdownView(blocks: description.blocks ?? [])
            .padding(.top, 12)
            .task(id: content.body) { await description.convert(content.body) }
        }
        PrOverviewStatus(panel: panel, state: state)
        PrOverviewThreads(panel: panel, state: state, onReveal: onReveal)
      }
      .padding(.top, Theme.Layout.editorPrOverviewTop)
      .padding(.trailing, Theme.Layout.editorPrOverviewTrailing)
      .padding(.bottom, Theme.Layout.editorPrOverviewBottom)
      .padding(.leading, Theme.Layout.editorPrOverviewLeading)
      .frame(minWidth: 0, maxWidth: Theme.Layout.editorPrOverviewMaxWidth, alignment: .leading)
      .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
  }
}

/// 頭の行（`.ovm`。間 8・mono 11.5・muted）: 状態の札・`#番号`・作者（頭文字の丸と名前）・「コミット N」・追加と削除の
/// 行数。区切りは `·`。幅に収まらなければ右で切る。
private struct PrOverviewMeta: View {
  let content: GitHubPullRequestContent
  @Environment(\.localization) private var l10n

  var body: some View {
    HStack(spacing: 8) {
      PrStatePill(isDraft: content.isDraft)
      Text("#\(content.number)")
      if let author = content.author {
        Text("·")
        HStack(spacing: 6) {
          PrAvatar(name: author)
          Text(author).foregroundStyle(Color.theme.textSecondary)
        }
      }
      Text("·")
      Text(l10n.format(.editorPrCommitTotal, content.commitCount))
      Text("·")
      PrLineCounts(additions: content.additions, deletions: content.deletions)
    }
    .font(Font.theme.editorPrOverviewMeta)
    .foregroundStyle(Color.theme.textMuted)
    .lineLimit(1)
    .fixedSize()
    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    .clipped()
  }
}

/// 状態の札（`.pill`。高さ 20・左右 9・丸・mono 11 semibold・前に 6 の点）: open は success の字に success .17 の地、
/// 下書きは弱い色。
private struct PrStatePill: View {
  let isDraft: Bool
  @Environment(\.localization) private var l10n

  private static let groundAlpha = 0.17

  var body: some View {
    let color = isDraft ? Color.theme.textMuted : Color.theme.success
    HStack(spacing: 6) {
      Circle().fill(color).frame(
        width: Theme.Layout.editorPrPillDot, height: Theme.Layout.editorPrPillDot)
      Text(l10n.string(isDraft ? .editorPrDraftState : .editorPrOpenState))
        .font(Font.theme.editorPrOverviewPill)
    }
    .foregroundStyle(color)
    .padding(.horizontal, Theme.Layout.editorPrPillPadX)
    .frame(height: Theme.Layout.editorPrPill)
    .background(Capsule().fill(color.opacity(Self.groundAlpha)))
  }
}

/// 頭文字の丸（`.av`。16・地 editorGhost・字 primary の sans 9 semibold）。頭文字はコメントの絵と同じ決まり。
struct PrAvatar: View {
  let name: String?

  var body: some View {
    Text(PrCommentPicture.initials(name))
      .font(Font.theme.editorPrAvatar)
      .foregroundStyle(Color.theme.textPrimary)
      .frame(width: Theme.Layout.editorPrAvatar, height: Theme.Layout.editorPrAvatar)
      .background(Circle().fill(Color(nsColor: Theme.Color.editorGhost)))
  }
}

/// 追加と削除の行数（`.stt`。間 6・mono 11）: `+追加`（diffAdded）と `−削除`（diffRemoved）。
struct PrLineCounts: View {
  let additions: Int
  let deletions: Int

  var body: some View {
    HStack(spacing: 6) {
      Text("+\(additions.formatted())").foregroundStyle(Color(nsColor: Theme.Color.diffAdded))
      Text("−\(deletions.formatted())").foregroundStyle(Color(nsColor: Theme.Color.diffRemoved))
    }
    .font(Font.theme.editorPrOverviewLines)
  }
}

/// ブランチの行（`.ovb`。間 8・mono 11.5・muted）: 先頭のブランチの札 → ベースのブランチの札・手元とのずれ（数え終わって
/// いれば）・区切り・「説明を表示」（説明が空なら出さない）。ずれの文は省かない。幅に収まらなければ、先にブランチの名前の
/// 中ほどを省き、名前を読める下限（上のバーの札と同じ字数）まで縮めても入らなければ、ずれを次の行へ送る（次の行のずれの
/// 文は折り返す）。ブランチの札と「説明を表示」がそれでも入らなければ、その行の右端で切れる。
private struct PrOverviewBranches: View {
  let panel: PrPanel
  let content: GitHubPullRequestContent
  @Environment(\.localization) private var l10n

  var body: some View {
    let drift = panel.pullRequest.drift
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) {
        branches
        if let drift { PrDriftNote(drift: drift).fixedSize().padding(.leading, 6) }
        descriptionToggle
      }
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          branches
          descriptionToggle
        }
        .frame(minWidth: 0, alignment: .leading)
        .clipped()
        if let drift {
          PrDriftNote(drift: drift).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .font(Font.theme.editorPrOverviewMeta)
    .foregroundStyle(Color.theme.textMuted)
    .lineLimit(1)
  }

  /// 先頭のブランチの札 → ベースのブランチの札。
  @ViewBuilder private var branches: some View {
    PrBranchChip(name: content.headRefName, glyph: EditorGlyphs.prBranch)
    EditorGlyphView(
      glyph: EditorGlyphs.arrowRight, size: Theme.Layout.editorPrOverviewGlyph,
      color: Color.theme.textMuted)
    PrBranchChip(name: content.baseRefName, glyph: nil)
  }

  @ViewBuilder private var descriptionToggle: some View {
    if !panel.pullRequestDescription.isEmpty(content.body) {
      EditorBarSeparator()
      EditorTextButton(
        title: l10n.string(
          panel.isDescriptionOpen ? .editorPrHideDescription : .editorPrShowDescription),
        trailingGlyph: EditorGlyphs.chevronDown
      ) { panel.isDescriptionOpen.toggle() }
    }
  }
}

/// ブランチの札（`.bch`。高さ 22・左右 8・角丸 6・地 ink .07・字 primary・印 12 muted と間 5）。名前は、幅に収まらなければ
/// 中ほどを省き、上のバーの札と同じ読める下限より縮めない。
private struct PrBranchChip: View {
  let name: String
  let glyph: EditorGlyphs.Glyph?
  @Environment(\.colorScheme) private var scheme

  private static let groundAlpha = 0.07

  var body: some View {
    HStack(spacing: 5) {
      if let glyph {
        EditorGlyphView(
          glyph: glyph, size: Theme.Layout.editorPrOverviewGlyph, color: Color.theme.textMuted)
      }
      EditorReadableName(name, prefixLength: Theme.Layout.editorBarChipReadablePrefix) {
        Text($0).foregroundStyle(Color.theme.textPrimary)
      }
    }
    .padding(.horizontal, Theme.Layout.editorPrBranchChipPadX)
    .frame(height: Theme.Layout.editorPrBranchChip)
    .background(
      RoundedRectangle(cornerRadius: Theme.Layout.editorPrBranchChipRadius)
        .fill(EditorInk(scheme).fill(Self.groundAlpha))
    )
  }
}

/// 手元とのずれ（`.okt`。間 5）: 一致は success の字とレ点（12・線 2）、未 push・未取得・数えない違いは注意の色と警告の印。
/// 先行と遅れの両方があれば、2 つの文を「・」でつなぐ。文を折り返すとき、印は 1 行目に揃える。
private struct PrDriftNote: View {
  let drift: BranchPullRequest.Drift
  @Environment(\.localization) private var l10n

  var body: some View {
    let inSync = drift == .inSync
    let color = inSync ? Color.theme.success : Color(nsColor: Theme.Color.editorCaution)
    HStack(alignment: .top, spacing: 5) {
      // 文の 1 行と同じ高さの見えない字と重ね、印を 1 行目の中央に置く。
      ZStack {
        Text(verbatim: " ").hidden().accessibilityHidden(true)
        EditorGlyphView(
          glyph: inSync ? EditorGlyphs.checkedOut : EditorGlyphs.warning,
          size: Theme.Layout.editorPrOverviewGlyph, color: color
        )
      }
      Text(PrPanelText.drift(drift, l10n))
    }
    .foregroundStyle(color)
  }
}
