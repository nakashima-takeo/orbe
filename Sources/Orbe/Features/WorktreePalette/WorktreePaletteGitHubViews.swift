import SwiftUI

/// Issues・PRs の一覧の上の、絞り込みのチップの並び。右に取得の状態と一覧のリポジトリ名。チップはクリックで切り替わる
/// （フォーカスは取らない——キーはいつも入力欄が受ける）。狭い窓ではチップの名前が縮む（件数は縮めない）。
struct WorktreePaletteChipBarView: View {
  let bar: WorktreePaletteChipBar
  let onToggle: (GitHubItemFilter) -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    HStack(spacing: 6) {
      ForEach(bar.chips, id: \.filter) { chip in
        WorktreePaletteFilterChip(title: title(chip.filter), count: chip.count, isOn: chip.isOn) {
          onToggle(chip.filter)
        }
      }
      Spacer(minLength: Theme.Space.step)
      if let status = bar.status {
        Text(
          l10n.string(
            status == .loading ? .worktreePaletteGitHubLoading : .worktreePaletteGitHubStale)
        )
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
        .lineLimit(1)
      }
      if let repository = bar.repository {
        HStack(spacing: 4) {
          MarkGlyph(kind: .repository, width: 10, color: Color.theme.textMuted)
            .frame(width: 10, height: 10)
          Text(repository)
            .font(Font.theme.meta)
            .foregroundStyle(Color.theme.textMuted)
            .lineLimit(1)
        }
      }
    }
    .padding(.horizontal, 12)
    .padding(.top, 7)
    .padding(.bottom, 6)
    .overlay(alignment: .bottom) {
      Rectangle().fill(Color.theme.surface1).frame(height: Theme.Stroke.hairline)
    }
  }

  private func title(_ filter: GitHubItemFilter) -> String {
    switch filter {
    case .assigned: l10n.string(.worktreePaletteFilterAssigned)
    case .authored: l10n.string(.worktreePaletteFilterAuthored)
    case .reviewRequested: l10n.string(.worktreePaletteFilterReviewRequested)
    }
  }
}

/// 絞り込みのチップ 1 つ。オンは accent の淡塗りと枠、件数は accent の明るい色。
private struct WorktreePaletteFilterChip: View {
  let title: String
  let count: Int?
  let isOn: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 5) {
        Text(title)
          .font(Font.theme.paneRow)
          .foregroundStyle(isOn ? Color.theme.textPrimary : Color.theme.textSecondary)
        if let count {
          Text("\(count)")
            .font(Font.theme.sectionLabel)
            .foregroundStyle(isOn ? Color.theme.accentBright : Color.theme.textMuted)
            .fixedSize()
        }
      }
      .lineLimit(1)
      .padding(.horizontal, 9)
      .frame(height: 22)
      .background(RoundedRectangle(cornerRadius: 6).fill(isOn ? Color.theme.tintAccent : .clear))
      .overlay(
        RoundedRectangle(cornerRadius: 6)
          .strokeBorder(
            isOn ? Color.theme.accentPrimary.opacity(0.6) : Color.theme.surface2,
            lineWidth: Theme.Stroke.hairline)
      )
      .contentShape(RoundedRectangle(cornerRadius: 6))
    }
    .buttonStyle(.plain)
    .focusable(false)
  }
}

/// 左レールの今のカテゴリ（Branches・Issues・PRs）に一致する行が無く、カテゴリ「すべて」には一致があるときの案内。
/// クリックで「すべて」へ移る。
struct WorktreePaletteCrossCategoryHint: View {
  let count: Int
  let action: () -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    HStack {
      Text(l10n.format(.worktreePaletteCrossCategoryHint, count))
      Spacer(minLength: Theme.Space.step)
      Text(l10n.string(.worktreePaletteCrossCategoryShowAll))
    }
    .font(Font.theme.meta)
    .foregroundStyle(Color.theme.textMuted)
    .lineLimit(1)
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(RoundedRectangle(cornerRadius: 6).fill(Color.theme.bgSunken))
    .overlay(
      RoundedRectangle(cornerRadius: 6)
        .strokeBorder(Color.theme.surface1, lineWidth: Theme.Stroke.hairline)
    )
    .padding(.horizontal, 8)
    .padding(.top, 6)
    .padding(.bottom, 2)
    .contentShape(Rectangle())
    .onTapGesture(perform: action)
  }
}

extension WorktreePaletteGitHubNote {
  /// Issues・PRs の一覧の欄（行の代わり）と、行が無いときの下部プレビューに出す言葉。
  func text(_ l10n: LocalizationStore) -> String {
    switch self {
    case .loading: l10n.string(.worktreePaletteGitHubLoading)
    case .unavailable(.ghMissing): l10n.string(.worktreePaletteGitHubGhMissing)
    case .unavailable(.ghUnauthed): l10n.string(.worktreePaletteGitHubGhUnauthed)
    case .unavailable(.notFound): l10n.string(.worktreePaletteGitHubNotFound)
    case .failed(let kind):
      l10n.string(
        kind == .issue
          ? .worktreePaletteGitHubFailedIssues : .worktreePaletteGitHubFailedPullRequests)
    case .empty(let kind):
      l10n.string(
        kind == .issue ? .worktreePaletteGitHubEmptyIssues : .worktreePaletteGitHubEmptyPullRequests
      )
    case .filteredEmpty(let kind):
      l10n.string(
        kind == .issue
          ? .worktreePaletteNoFilteredIssues
          : .worktreePaletteNoFilteredPullRequests)
    }
  }
}
