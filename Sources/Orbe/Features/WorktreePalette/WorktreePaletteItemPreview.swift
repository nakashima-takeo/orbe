import SwiftUI

/// Issue・PR の行の下部プレビュー。見出し（番号とタイトル）と右の補足、本文の先頭 2 行、下の操作欄。操作欄は、↵ で
/// どのブランチをどう用意するか（`WorktreeBranchPlan`。ベースブランチの並び・開くブランチ・扱えない理由）と、`⌘I` が
/// 効くときだけ出す「プロンプトに渡す」のチェック。表示だけでクリックは受けない（チェックの切り替えは `⌘I`、
/// ベースブランチの切り替えは `⇧⇥`）。
struct WorktreePaletteItemPreview: View {
  @Bindable var model: WorktreePaletteModel
  let item: GitHubOpenItem
  @Environment(\.localization) private var l10n
  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    WorktreePalettePreviewFrame {
      HStack(spacing: 7) {
        fontResolver.text("#\(item.number) \(item.title)", base: Theme.Typography.chrome)
          .font(Font.theme.chrome)
          .foregroundStyle(Color.theme.textPrimary)
          .lineLimit(1)
          .truncationMode(.tail)
        Spacer(minLength: Theme.Space.step)
        badges
      }
      if !excerpt.isEmpty {
        fontResolver.text(excerpt, base: Theme.Typography.meta)
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textSecondary)
          .lineLimit(2)
          .lineSpacing(2)
          .fixedSize(horizontal: false, vertical: true)
      }
      controls
    }
  }

  /// 本文を、空白をまとめた平文にしたもの。
  private var excerpt: String {
    item.bodyText.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  @ViewBuilder private var badges: some View {
    HStack(spacing: 5) {
      if let pullRequest = item.pullRequest {
        Text("\(pullRequest.baseRefName) ← \(headLabel(pullRequest))")
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.middle)
        WorktreePaletteTag(
          text: "+\(pullRequest.additions) -\(pullRequest.deletions)", tone: .plain)
        reviewStage(pullRequest)
      } else {
        ForEach(item.labels, id: \.self) { WorktreePaletteTag(text: $0, tone: .plain) }
        meta(issueMeta)
      }
    }
  }

  /// 下書きか、レビュー状態。下書きならレビュー状態は出さない。
  @ViewBuilder private func reviewStage(_ pullRequest: GitHubOpenItem.PullRequest) -> some View {
    if pullRequest.isDraft {
      WorktreePaletteTag(text: l10n.string(.worktreePalettePRDraft), tone: .plain)
    } else {
      switch pullRequest.review {
      case .reviewRequired?: meta(l10n.string(.worktreePalettePRReviewRequired))
      case .approved?: meta(l10n.string(.worktreePalettePRApproved))
      case .changesRequested?: meta(l10n.string(.worktreePalettePRChangesRequested))
      case nil: EmptyView()
      }
    }
  }

  /// head のリポジトリが一覧のリポジトリと違えば `<owner>:<head>`。
  private func headLabel(_ pullRequest: GitHubOpenItem.PullRequest) -> String {
    guard let head = pullRequest.headRepository, head != model.source.repository?.gitHub.repo
    else { return pullRequest.headRefName }
    return "\(head.owner):\(pullRequest.headRefName)"
  }

  /// 「担当: <担当者>（自分なら「自分」） · <更新の相対日時>」。担当者がいなければ相対日時だけ。
  private var issueMeta: String {
    let login = model.source.repository?.gitHub.login
    let assignees = item.assignees.map {
      GitHubOpenItem.isSameLogin($0, login) ? l10n.string(.worktreePaletteSelf) : $0
    }
    let updated = ElapsedText.ago(item.updatedAt, now: model.openedAt, language: l10n.language)
    guard !assignees.isEmpty else { return updated }
    return l10n.format(.worktreePalettePreviewAssignees, assignees.joined(separator: ", "))
      + " · " + updated
  }

  /// ↵ でどのブランチをどう用意するか（ベースブランチの並び・開くブランチ・扱えない理由）と、右寄せの「プロンプトに渡す」。
  private var controls: some View {
    HStack(spacing: 6) {
      plan
      Spacer(minLength: Theme.Space.step)
      if model.offersFirstInput { passToggle.layoutPriority(1) }
    }
    .padding(.top, 4)
    .overlay(alignment: .top) {
      Rectangle().fill(Color.theme.surface1).frame(height: Theme.Stroke.hairline)
    }
  }

  /// 狭い窓では、ベースの並びと開くブランチの言葉が先に縮む（「プロンプトに渡す」は縮めない）。
  @ViewBuilder private var plan: some View {
    switch model.selectedItemPlan {
    case .create?, .pending?, nil:
      if item.pullRequest == nil {
        WorktreePaletteBaseChoices(model: model)
      } else {
        hint(l10n.format(.worktreePalettePreviewOpenHead, item.pullRequest?.headRefName ?? ""))
      }
    case .open?:
      if item.pullRequest == nil {
        hint(
          l10n.format(
            .worktreePalettePreviewOpenBranch, WorktreeBranchPlanner.issueBranchName(item.number)))
      } else {
        hint(l10n.format(.worktreePalettePreviewOpenHead, item.pullRequest?.headRefName ?? ""))
      }
    case .unavailable(let reason)?:
      Text(reason.text(l10n, short: false))
        .font(Font.theme.sectionLabel)
        .foregroundStyle(Color.theme.conflict)
        .lineLimit(1)
        .truncationMode(.tail)
    }
  }

  /// チェックと「#N をプロンプトに渡す」と `⌘I`（表示だけ）。
  private var passToggle: some View {
    let on = model.passesFirstInput
    return HStack(spacing: 5) {
      ZStack {
        RoundedRectangle(cornerRadius: 3)
          .fill(on ? Color.theme.accentPrimary : .clear)
        RoundedRectangle(cornerRadius: 3)
          .strokeBorder(
            on ? Color.theme.accentPrimary : Color.theme.borderInk.opacity(0.18),
            lineWidth: Theme.Stroke.hairline)
        if on {
          Text("✓").font(Font.theme.sectionLabel).foregroundStyle(Color.theme.onAccent)
        }
      }
      .frame(width: 13, height: 13)
      Text(
        l10n.format(
          item.pullRequest == nil ? .worktreePalettePassIssue : .worktreePalettePassPullRequest,
          "\(item.number)")
      )
      .font(Font.theme.meta)
      .foregroundStyle(on ? Color.theme.textPrimary : Color.theme.textSecondary)
      .lineLimit(1)
      .fixedSize()
      hint("⌘I")
    }
    .padding(.horizontal, 6)
    .padding(.vertical, 1.5)
  }

  private func meta(_ text: String) -> some View {
    Text(text)
      .font(Font.theme.meta)
      .foregroundStyle(Color.theme.textMuted)
      .lineLimit(1)
      .fixedSize()
  }

  private func hint(_ text: String) -> some View {
    Text(text)
      .font(Font.theme.sectionLabel)
      .foregroundStyle(Color.theme.textMuted)
      .lineLimit(1)
      .truncationMode(.middle)
  }
}

extension WorktreeBranchUnavailable {
  /// 扱えない理由。長い形（下部プレビュー）は、なぜ開けないかを示し、直せるものは直し方も示す。短い形はフッター用。
  func text(_ l10n: LocalizationStore, short: Bool) -> String {
    switch self {
    case .noRemote(let repo):
      l10n.format(
        short ? .worktreePaletteReasonNoRemoteShort : .worktreePaletteReasonNoRemote, repo.value)
    case .headRepositoryGone:
      l10n.string(
        short
          ? .worktreePaletteReasonHeadRepoGoneShort : .worktreePaletteReasonHeadRepoGone
      )
    case .localBranchUnverified(let name):
      l10n.format(
        short
          ? .worktreePaletteReasonUnverifiedShort
          : .worktreePaletteReasonUnverified, name)
    case .notFound(let name):
      l10n.format(
        short ? .worktreePaletteReasonNotFoundShort : .worktreePaletteReasonNotFound, name)
    case .cannotCreate(let name):
      l10n.format(
        short ? .worktreePaletteReasonCannotCreateShort : .worktreePaletteReasonCannotCreate, name)
    }
  }
}
