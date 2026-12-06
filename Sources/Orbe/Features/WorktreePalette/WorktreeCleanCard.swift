import SwiftUI

/// worktree パレットの掃除の中身（右ペインの一覧・下部プレビュー・フッターの中央）。コンテナは `WorktreePaletteCard` が持つ。
///
/// 3 画面（選択 / 削除中 / 一部失敗）は**同じコンテナの中身が入れ替わるだけ**で、枠・`❯`・高さの契約は共通。
/// 画面の別は `WorktreeCleanModel.phase` が状態から導き、View は保存フラグを持たない。

/// 掃除の一覧。選択画面は群見出し付きの全 worktree、削除中と一部失敗は**選んだ行だけ**が
/// 実行順に並ぶ（未選択は畳んで非表示・群見出しは出さない）。
struct WorktreeCleanList: View {
  @Bindable var model: WorktreeCleanModel
  var listFocused = true
  var onSelectFailure: (String) -> Void = { _ in }
  var onRetryFailure: (String) -> Void = { _ in }
  var onOpenFailure: (String) -> Void = { _ in }
  @Environment(\.localization) private var l10n

  /// 群見出しの並びと語彙（safe → caution → inUse の固定順）。
  private struct Section {
    let group: CleanGroup
    let key: L10nKey
    /// caution だけ警告色で出す。
    var warn = false
  }

  private static let sections: [Section] = [
    Section(group: .safe, key: .worktreeCleanSectionSafe),
    Section(group: .caution, key: .worktreeCleanSectionCaution, warn: true),
    Section(group: .inUse, key: .worktreeCleanSectionInUse),
  ]

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          if model.phase == .selecting {
            selection
          } else {
            run
          }
        }
        .padding(6)
      }
      .scrollIndicators(.automatic)
      .onChange(of: model.scrollTargetID, initial: true) {
        guard let id = model.scrollTargetID else { return }
        proxy.scrollTo(id)
      }
    }
  }

  /// 選択画面。**空の群は見出しごと出さない**。
  /// 分類が 1 行も出ていない間は、一覧の初回ロードと同じスケルトン行で空フレームを埋める
  /// ——掃除は即座に開き、行は prune 後の分類が返ってから一度に出る。
  @ViewBuilder private var selection: some View {
    if model.rows.isEmpty && model.classificationPending {
      ForEach(Array(WorktreePaletteSkeletonRow.widths.enumerated()), id: \.offset) { _, width in
        WorktreePaletteSkeletonRow(barWidth: width)
      }
    } else {
      let visible = Self.sections.filter { section in
        model.rows.contains { $0.group == section.group }
      }
      ForEach(Array(visible.enumerated()), id: \.element.group) { index, section in
        sectionLabel(section.key, warn: section.warn, first: index == 0)
        ForEach(model.rows.filter { $0.group == section.group }) { row in
          WorktreeCleanRow(model: model, row: row, listFocused: listFocused)
        }
      }
    }
  }

  /// 削除中・一部失敗。行も件数も実行順の配列だけから出る。
  @ViewBuilder private var run: some View {
    if let run = model.run {
      ForEach(Array(run.requests.enumerated()), id: \.element.path) { index, request in
        WorktreeCleanRunRow(
          request: request, state: run.states[index],
          cursor: model.phase == .failed && model.failureTargetPath == request.path,
          showsActions: model.phase == .failed,
          onSelect: { onSelectFailure(request.path) },
          onRetry: { onRetryFailure(request.path) },
          onOpen: { onOpenFailure(request.path) })
      }
    }
  }

  /// 群見出し（選択対象外・大文字・極小・letterSpacing 1）。caution だけ警告色。
  private func sectionLabel(_ key: L10nKey, warn: Bool, first: Bool) -> some View {
    Text(l10n.string(key).uppercased())
      .font(Font.theme.sectionLabel)
      .tracking(Theme.Typography.trackingLabel)
      .foregroundStyle(warn ? Color.theme.stateWaiting : Color.theme.textMuted)
      .padding(.top, first ? 3 : 7)
      .padding(.horizontal, 10)
      .padding(.bottom, 3)
  }
}

/// 掃除のフッターの中央。画面ごとのヒント・進捗・件数のみを表示する（実行・再試行ボタンは
/// `WorktreePaletteFooter` の専用スロットが持つ）。
struct WorktreeCleanFooterCenter: View {
  @Bindable var model: WorktreeCleanModel
  @Environment(\.localization) private var l10n

  var body: some View {
    switch model.phase {
    case .selecting:
      Text(l10n.string(.worktreeCleanSelectHint))
        .foregroundStyle(Color.theme.textMuted)
    case .deleting:
      // 分子は完了した件数（成功＋失敗）。分母が総数なので、成功だけだと ✓/✕ の付いた行と食い違う。
      Text(
        l10n.format(.worktreeCleanProgress, model.settledCount, model.totalCount) + " · "
          + l10n.string(.worktreeCleanCollapsedNote)
      )
      .foregroundStyle(Color.theme.textMuted)
    case .failed:
      Text(l10n.format(.worktreeCleanTally, model.doneCount, model.failedCount))
        .foregroundStyle(CleanTone.danger.foreground)
    }
  }

  /// 削除ボタンの文言（＝実行の総量）。ブランチも消える行が選ばれているときだけ内訳を付ける
  /// ——0 件の内訳はノイズなので、無いときは worktree 数だけを言う。
  ///
  /// 件数付きの名詞は**断片として `plural` で組んでから**テンプレートへ差す（`%@` は損失の内訳と
  /// 同じ組み方）。2 つの数がそれぞれ単複を持つので、テンプレート側に数を渡すとキーが組合せで増える。
  static func executeLabel(model: WorktreeCleanModel, l10n: LocalizationStore) -> String {
    let worktrees = l10n.plural(
      model.selectedCount, one: .worktreeCleanExecuteWorktreesOne,
      other: .worktreeCleanExecuteWorktreesOther)
    guard model.branchDeleteCount > 0 else {
      return l10n.format(.worktreeCleanExecute, worktrees)
    }
    let branches = l10n.plural(
      model.branchDeleteCount, one: .worktreeCleanExecuteBranchesOne,
      other: .worktreeCleanExecuteBranchesOther)
    return l10n.format(.worktreeCleanExecuteWithBranches, worktrees, branches)
  }
}

/// 掃除の下部プレビュー（選択画面だけ）。カーソル行の名前とブランチ、行に載ったチップと、チップの枠（最大 2 枚）に載らなかった語、
/// 失うものの内訳を出す。チェックした確認群（消えるものがある群）の行のうちブランチを持つ行では、ブランチの扱い（`残す` / `削除`。`⇧⇥` と
/// クリックで切り替え）を出す。
struct WorktreeCleanPreview: View {
  @Bindable var model: WorktreeCleanModel
  var onChooseBranch: ((CleanBranchChoice) -> Void)?
  @Environment(\.localization) private var l10n
  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    if let row = model.cursorRow {
      WorktreePalettePreviewFrame {
        HStack(spacing: 7) {
          (fontResolver.text(row.name, base: Theme.Typography.chrome)
            .foregroundStyle(Color.theme.textPrimary)
            + Text(" · ").foregroundStyle(Color.theme.textMuted)
            + fontResolver.text(row.meta, base: Theme.Typography.chrome)
            .foregroundStyle(Color.theme.textMuted))
            .font(Font.theme.chrome)
            .lineLimit(1)
            .truncationMode(.tail)
          Spacer(minLength: Theme.Space.step)
          HStack(spacing: 5) {
            ForEach(row.chips + row.overflowNotes) { WorktreeCleanChip(chip: $0) }
          }
          .fixedSize()
        }
        if !row.lossNotes.isEmpty {
          Text(l10n.format(.worktreeCleanLossNote, lossNote(row)))
            .font(Font.theme.meta)
            .foregroundStyle(Color.theme.stateWaiting)
            .lineLimit(2)
        }
        if model.canChooseBranch(row), let branch = row.branch {
          branchChoice(row, branch)
        }
      }
    }
  }

  private func lossNote(_ row: CleanRow) -> String {
    row.lossNotes.map { WorktreeCleanChip.text($0, l10n) }.joined(separator: " · ")
  }

  /// `ブランチ <名前>:` ＋ `残す` / `削除` ＋ `⇧⇥`。
  private func branchChoice(_ row: CleanRow, _ branch: String) -> some View {
    HStack(spacing: Theme.Space.step) {
      Text(l10n.format(.worktreeCleanBranchLabel, branch))
        .foregroundStyle(Color.theme.textMuted)
        .lineLimit(1)
        .truncationMode(.middle)
      segment(.worktreeCleanBranchKeep, choice: .keep, row: row)
      segment(.worktreeCleanBranchDelete, choice: .delete, row: row)
      Text("⇧⇥")
        .font(Font.theme.sectionLabel)
        .foregroundStyle(Color.theme.textMuted)
        .fixedSize()
      Spacer(minLength: 0)
    }
    .font(Font.theme.meta)
    .padding(.top, 4)
    .overlay(alignment: .top) {
      Rectangle().fill(Color.theme.surface1).frame(height: Theme.Stroke.hairline)
    }
  }

  private func segment(_ key: L10nKey, choice: CleanBranchChoice, row: CleanRow) -> some View {
    CleanCapsuleButton(text: l10n.string(key), active: model.branchChoice(of: row) == choice) {
      if let onChooseBranch {
        onChooseBranch(choice)
      } else {
        model.chooseBranch(choice)
      }
    }
  }
}
