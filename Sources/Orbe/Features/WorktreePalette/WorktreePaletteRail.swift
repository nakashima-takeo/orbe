import SwiftUI

/// 2 ペインのカードの左レール（すべて / Branches / Issues / PRs / 掃除）。選んでいる項目は、左レールを操作して
/// いれば選択の塗りと accent の内枠で、一覧・フィルターを操作していれば無彩の淡塗りで示す。ホバー時は無彩の淡塗りと
/// 枠・文字強調で押せる反応だけを出し、カテゴリとフォーカスはクリックで切り替える。切り替えをロックしている間は減光し、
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
    return WorktreePaletteRailItem(
      glyph: glyph(category), title: title(category), count: count(category),
      active: active, focused: focused, isLocked: model.isCategoryLocked
    ) {
      model.selectCategory(category)
    }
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

private struct WorktreePaletteRailItem: View {
  let glyph: MarkGlyphKind
  let title: String
  let count: Int?
  let active: Bool
  let focused: Bool
  let isLocked: Bool
  let action: () -> Void
  @State private var hovering = false

  private var isHovered: Bool { hovering && !isLocked }

  var body: some View {
    HStack(spacing: 7) {
      MarkGlyph(kind: glyph, width: 11, color: glyphColor)
        .frame(width: 12, height: 12)
      Text(title)
        .font(Font.theme.chrome)
        .foregroundStyle(titleColor)
        .lineLimit(1)
      Spacer(minLength: 0)
      if let count {
        Text("\(count)")
          .font(Font.theme.meta)
          .foregroundStyle(countColor)
          .lineLimit(1)
          .fixedSize()
      }
    }
    .padding(.horizontal, Theme.Space.step)
    .frame(height: 26)
    .background(RoundedRectangle(cornerRadius: 6).fill(fill))
    .overlay {
      if let borderColor {
        RoundedRectangle(cornerRadius: 6)
          .strokeBorder(borderColor, lineWidth: Theme.Stroke.hairline)
      }
    }
    .contentShape(Rectangle())
    .onTapGesture(perform: action)
    .onHover { hovering = $0 }
    .onChange(of: isLocked) { if isLocked { hovering = false } }
  }

  private var fill: Color {
    if focused { return Color.theme.selectionFill }
    if active {
      return isHovered ? Color.theme.surfaceInk.opacity(0.11) : Color.theme.plainPillFill
    }
    return isHovered ? Color.theme.smallPillFill : .clear
  }

  private var borderColor: Color? {
    if focused { return Color.theme.accentPrimary.opacity(0.4) }
    guard isHovered else { return nil }
    return active ? Color.theme.surface2 : Color.theme.surface1
  }

  private var glyphColor: Color {
    if focused { return Color.theme.accentBright }
    if active { return isHovered ? Color.theme.textPrimary : Color.theme.textSecondary }
    return isHovered ? Color.theme.textSecondary : Color.theme.textMuted
  }

  private var titleColor: Color {
    (active || isHovered) ? Color.theme.textPrimary : Color.theme.textSecondary
  }

  private var countColor: Color {
    if focused { return Color.theme.accentBright }
    return (active && isHovered) ? Color.theme.textSecondary : Color.theme.textMuted
  }
}
