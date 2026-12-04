import SwiftUI

/// 2 ペインのカードの左レール（すべて / Branches / Issues / PRs / 掃除）。選んでいる項目は、左レールを操作して
/// いれば選択の塗りと accent の内枠で、一覧を操作していれば無彩の淡塗りで示す。切り替えをロックしている間は減光し、
/// クリックを受けない。
struct WorktreePaletteRail: View {
  @Bindable var model: WorktreePaletteModel
  @Environment(\.localization) private var l10n

  static let width: CGFloat = 142

  var body: some View {
    VStack(alignment: .leading, spacing: 1) {
      item(.all)
      item(.branches)
      item(.issues)
      item(.pullRequests)
      Rectangle()
        .fill(Color.theme.surface1)
        .frame(height: Theme.Stroke.hairline)
        .padding(.vertical, 5)
        .padding(.horizontal, Theme.Space.hair)
      item(.clean)
      Spacer(minLength: 0)
      Text(l10n.string(.worktreePaletteRailHint))
        .font(Font.theme.sectionLabel)
        .foregroundStyle(Color.theme.textMuted)
        .opacity(0.78)
        .lineLimit(1)
        .padding(.horizontal, Theme.Space.step)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }
    .padding(6)
    .frame(width: Self.width, alignment: .leading)
    .frame(maxHeight: .infinity, alignment: .top)
    .background(Color.theme.railFill)
    .opacity(model.isCategoryLocked ? Theme.Opacity.disabled : 1)
    .allowsHitTesting(!model.isCategoryLocked)
  }

  private func item(_ category: WorktreePaletteCategory) -> some View {
    let active = model.category == category
    let focused = active && model.activePane == .rail
    return HStack(spacing: 7) {
      MarkGlyph(
        kind: glyph(category), width: 11, color: glyphColor(active: active, focused: focused)
      )
      .frame(width: 12, height: 12)
      Text(title(category))
        .font(Font.theme.chrome)
        .foregroundStyle(active ? Color.theme.textPrimary : Color.theme.textSecondary)
        .lineLimit(1)
      Spacer(minLength: 0)
      if let count = count(category) {
        Text("\(count)")
          .font(Font.theme.meta)
          .foregroundStyle(focused ? Color.theme.accentBright : Color.theme.textMuted)
          .lineLimit(1)
          .fixedSize()
      }
    }
    .padding(.horizontal, Theme.Space.step)
    .frame(height: 26)
    .background(
      RoundedRectangle(cornerRadius: 6)
        .fill(focused ? Color.theme.selectionFill : active ? Color.theme.plainPillFill : .clear)
    )
    .overlay {
      if focused {
        RoundedRectangle(cornerRadius: 6)
          .strokeBorder(Color.theme.accentPrimary.opacity(0.4), lineWidth: Theme.Stroke.hairline)
      }
    }
    .contentShape(Rectangle())
    .onTapGesture { model.selectCategory(category) }
  }

  private func glyphColor(active: Bool, focused: Bool) -> Color {
    if focused { return Color.theme.accentBright }
    return active ? Color.theme.textSecondary : Color.theme.textMuted
  }

  private func glyph(_ category: WorktreePaletteCategory) -> MarkGlyphKind {
    switch category {
    case .all: .list
    case .branches: .branch
    case .issues: .issue
    case .pullRequests: .pullRequest
    case .clean: .trash
    }
  }

  private func title(_ category: WorktreePaletteCategory) -> String {
    switch category {
    case .all: l10n.string(.worktreePaletteCategoryAll)
    case .branches: "Branches"
    case .issues: "Issues"
    case .pullRequests: "PRs"
    case .clean: l10n.string(.worktreePaletteCategoryClean)
    }
  }

  /// Branches は検索で残った本体の行とブランチの行の数、Issues・PRs は検索で残った項目の数（絞り込みの札の前。一覧が
  /// まだ届いていなければ出さない）、すべてはその和。掃除は安全群（消しても失うものが無い worktree）の件数（分類の
  /// 完了前は出さない）。
  private func count(_ category: WorktreePaletteCategory) -> Int? {
    switch category {
    case .all: model.listSummary.allCount
    case .branches: model.branchCount
    case .issues: model.listSummary.issueCount
    case .pullRequests: model.listSummary.pullRequestCount
    case .clean: model.cleanCandidateCount
    }
  }
}
