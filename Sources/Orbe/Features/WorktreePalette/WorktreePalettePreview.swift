import SwiftUI

/// 下部プレビューの中身。行の種別と事実（git の列挙・作業ツリーの汚れ・upstream との差）から組む値で、View は
/// 描くだけにする。事実から言えないことは書かない。
struct WorktreePalettePreviewContent: Equatable {
  var title: String
  /// 見出しに続けて淡く出す語（パス）。
  var titleDetail: String?
  /// 右の補足（行の種別を言う語）。
  var badge: String?
  /// 右の補足（`badge`）を accent の札で出すか（false なら淡い文字で出す）。
  var badgeIsTag = false
  var body: String?
  var bodyMuted = false
  /// ベースの選択肢の並びを出す（作成・クイック作成の行）。
  var showsBases = false

  /// 行が無ければ「一致する項目がありません」。
  static func make(_ item: WorktreePaletteItem?, l10n: LocalizationStore) -> Self {
    guard let item else {
      return Self(
        title: l10n.string(.worktreePalettePreviewNoMatch),
        body: l10n.string(.worktreePalettePreviewNoMatchBody), bodyMuted: true)
    }
    switch item.kind {
    case .directory(let path):
      return Self(title: l10n.string(.worktreePaletteThisDirectory), titleDetail: tilde(path))
    case .main(let main):
      return Self(
        title: main.branch ?? (main.path as NSString).lastPathComponent,
        titleDetail: tilde(main.path), badge: l10n.string(.worktreePalettePreviewMain),
        body: l10n.string(.worktreePalettePreviewMainBody))
    case .quickCreate(let name):
      return Self(
        title: l10n.string(.worktreePalettePreviewQuickTitle),
        badge: l10n.format(.worktreePalettePreviewProvisional, name),
        body: l10n.string(.worktreePalettePreviewQuickBody), bodyMuted: true, showsBases: true)
    case .create(let name):
      return Self(
        title: l10n.format(.worktreePalettePreviewCreateTitle, name),
        badge: l10n.string(.worktreePalettePreviewNoUpstream), badgeIsTag: true, showsBases: true)
    case .branch(let branch):
      return make(branch, l10n: l10n)
    case .issue(let item), .pullRequest(let item, _):
      // 描くのは `WorktreePaletteItemPreview`。ここでは見出しだけを持つ。
      return Self(title: "#\(item.number) \(item.title)")
    }
  }

  private static func make(_ branch: WorktreeBranchItem, l10n: LocalizationStore) -> Self {
    let path = branch.path.map(tilde)
    switch branch.tier {
    case .unoccupied:
      let target = path ?? branch.name
      let dirty = branch.status.map { $0.modified + $0.untracked } ?? 0
      return Self(
        title: branch.name, titleDetail: path, badge: l10n.string(.worktreePalettePreviewResume),
        body: dirty > 0
          ? l10n.format(
            dirty == 1
              ? .worktreePalettePreviewDirtyBodyOne
              : .worktreePalettePreviewDirtyBodyOther, dirty, target)
          : l10n.format(.worktreePalettePreviewResumeBody, target))
    case .notCheckedOut:
      if case .remoteBranch(let remote, _) = branch.destination {
        return Self(
          title: branch.name, badge: l10n.string(.worktreePalettePreviewRemote),
          body: l10n.format(
            .worktreePalettePreviewRemoteBody, remote, GitBranch.localName(fromRemote: remote)))
      }
      let body: String
      if let sync = branch.sync, sync.isFastForwardable {
        body = l10n.format(
          sync.behind == 1
            ? .worktreePalettePreviewBehindBodyOne : .worktreePalettePreviewBehindBodyOther,
          sync.upstream.short, sync.behind)
      } else {
        body = l10n.string(.worktreePalettePreviewLocalBody)
      }
      return Self(
        title: branch.name, badge: l10n.string(.worktreePalettePreviewLocal), body: body)
    case .occupied:
      return Self(
        title: branch.name, titleDetail: path, badge: l10n.string(.worktreePalettePreviewInTab),
        body: l10n.format(.worktreePalettePreviewInTabBody, path ?? branch.name))
    }
  }

  private static func tilde(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
  }
}

/// 一覧の下部プレビュー。選んでいる行に連動し、作成・クイック作成の行ではベースの選択肢の並びと `⇧⇥` を出す。
/// Issue・PR の行は `WorktreePaletteItemPreview` が描く。一覧側では表示だけで、クリックを受けない（ベースをマウスで
/// 選ぶ入口は行の「<ベース> から」）。
struct WorktreePalettePreview: View {
  @Bindable var model: WorktreePaletteModel
  @Environment(\.localization) private var l10n
  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    if !model.hasLoadedOnce {
      // 一覧が届く前は中身を描かない。高さは、届いた直後に選ばれる本体の行（見出しと 1 行の説明）にそろえる。
      WorktreePalettePreviewFrame {
        Text(verbatim: " ").font(Font.theme.chrome).hidden()
        Text(verbatim: " ").font(Font.theme.meta).hidden()
      }
    } else if let item = model.selectedItem?.gitHubItem {
      WorktreePaletteItemPreview(model: model, item: item)
    } else if model.selectedItem == nil, let note = model.listSummary.gitHubNote {
      // 一覧の場所の状態（読み込み中・使えない・0 件）をそのまま言う。検索の結果ではないので「一致する項目が
      // ありません」とは言わない。
      WorktreePalettePreviewFrame {
        Text(note.text(l10n))
          .font(Font.theme.chrome)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
      }
    } else {
      branchPreview
    }
  }

  private var branchPreview: some View {
    let content = WorktreePalettePreviewContent.make(model.selectedItem, l10n: l10n)
    return WorktreePalettePreviewFrame {
      HStack(spacing: 7) {
        title(content)
        Spacer(minLength: Theme.Space.step)
        if let badge = content.badge {
          if content.badgeIsTag {
            WorktreePaletteTag(text: badge, tone: .accent)
          } else {
            Text(badge)
              .font(Font.theme.meta)
              .foregroundStyle(Color.theme.textMuted)
              .lineLimit(1)
              .fixedSize()
          }
        }
      }
      if let body = content.body {
        fontResolver.text(body, base: Theme.Typography.meta)
          .font(Font.theme.meta)
          .foregroundStyle(content.bodyMuted ? Color.theme.textMuted : Color.theme.textSecondary)
          .lineLimit(2)
          .lineSpacing(2)
          .fixedSize(horizontal: false, vertical: true)
      }
      if content.showsBases {
        WorktreePaletteBaseChoices(model: model)
          .padding(.top, 4)
          .overlay(alignment: .top) {
            Rectangle().fill(Color.theme.surface1).frame(height: Theme.Stroke.hairline)
          }
      }
    }
  }

  private func title(_ content: WorktreePalettePreviewContent) -> some View {
    let main = fontResolver.text(content.title, base: Theme.Typography.chrome)
      .foregroundStyle(
        model.selectedItem == nil ? Color.theme.textMuted : Color.theme.textPrimary)
    let line =
      content.titleDetail.map {
        main + Text("  ")
          + fontResolver.text($0, base: Theme.Typography.chrome)
          .foregroundStyle(Color.theme.textMuted)
      } ?? main
    return
      line
      .font(Font.theme.chrome)
      .lineLimit(1)
      .truncationMode(.tail)
  }

}

/// ベースの選択肢の並び（前回 / 既定 / 現在 / ほかで選んだ名前 / ほか…）と `⇧⇥`。選んでいるものを強調する。
struct WorktreePaletteBaseChoices: View {
  @Bindable var model: WorktreePaletteModel
  @Environment(\.localization) private var l10n

  var body: some View {
    HStack(spacing: 6) {
      Text(l10n.string(.worktreePaletteBaseLabel))
        .font(Font.theme.sectionLabel)
        .foregroundStyle(Color.theme.textMuted)
        .fixedSize()
      ForEach(model.baseChoices, id: \.role) { choice in
        WorktreePaletteBaseChip(
          title: choice.role == .other ? l10n.string(.worktreePaletteBaseOther) : choice.name,
          tag: tag(for: choice.role), selected: choice == model.selectedBaseChoice)
      }
      Text("⇧⇥")
        .font(Font.theme.sectionLabel)
        .foregroundStyle(Color.theme.textMuted)
        .fixedSize()
      Spacer(minLength: 0)
    }
  }

  private func tag(for role: WorktreeBaseRole) -> String? {
    switch role {
    case .previous: l10n.string(.worktreePaletteBasePreviousTag)
    case .defaultBranch: l10n.string(.worktreePaletteDefaultTag)
    case .current: l10n.string(.worktreePaletteCurrentTag)
    case .picked, .other: nil
    }
  }
}

/// 下部プレビューの枠（上の罫線・沈んだ背景・余白）。一覧と掃除の画面が共有する。
struct WorktreePalettePreviewFrame<Content: View>: View {
  @ViewBuilder let content: () -> Content

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      content()
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 9)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.theme.bgSunken)
    .overlay(alignment: .top) {
      Rectangle().fill(Color.theme.surface1).frame(height: Theme.Stroke.hairline)
    }
  }
}

/// ベースの選択肢 1 つ（表示だけ）。選んでいるものは accent の淡塗りと枠。タグ（「既定」等）は accent。ウィンドウが狭くて
/// 並びきらないときは名前の中ほどが省略される（タグは省略しない）。
struct WorktreePaletteBaseChip: View {
  let title: String
  let tag: String?
  let selected: Bool

  var body: some View {
    HStack(spacing: 4) {
      Text(title)
        .font(Font.theme.meta)
        .foregroundStyle(selected ? Color.theme.textPrimary : Color.theme.textSecondary)
        .lineLimit(1)
        .truncationMode(.middle)
      if let tag {
        Text(tag)
          .font(Font.theme.sectionLabel)
          .foregroundStyle(Color.theme.accentPrimary)
          .lineLimit(1)
          .fixedSize()
      }
    }
    .padding(.horizontal, 7)
    .padding(.vertical, 1.5)
    .background(
      RoundedRectangle(cornerRadius: 5).fill(selected ? Color.theme.tintAccent : .clear)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 5)
        .strokeBorder(
          selected ? Color.theme.accentPrimary.opacity(0.55) : Color.theme.borderInk.opacity(0.14),
          lineWidth: Theme.Stroke.hairline)
    )
  }
}
