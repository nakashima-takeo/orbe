import SwiftUI

// 掃除の 1 行。**3 画面は同じ行の別の時点**なので、行頭のグリフと meta 列だけが入れ替わり、
// 器（最小の高さ 28・左右の padding 10・radius 8・gap 8・13px の行頭・末尾省略の meta）は共通の契約として保つ。

/// トーン → 色の唯一の写像。**語彙のピルも失敗行の赤もここだけを通る**——同じ意味の色に到達する経路を
/// 2 本持つと、写像を直した日に片方が取り残される。
extension CleanTone {
  /// 文字色。塗りのない素文字はこれだけを使う。
  var foreground: Color {
    switch self {
    case .loss: return Color.theme.stateWaiting
    case .safe: return Color.theme.success
    case .neutral: return Color.theme.textMuted
    case .danger: return Color.theme.danger
    case .status: return Color.theme.stateWorking
    }
  }

  /// 塗り（ピルの地・失敗行の帯）。
  var fill: Color {
    switch self {
    case .loss: return Color.theme.tintWaiting
    case .safe: return Color.theme.tintSuccess
    case .neutral: return Color.theme.plainPillFill
    case .danger: return Color.theme.tintRed
    case .status: return .clear
    }
  }
}

/// 選択画面の 1 行。詳細（札の枠に載らなかった語・失うものの内訳・ブランチの扱い）は下部プレビューが持つ。
/// **背景ハイライトはカーソル行だけ**——チェック状態は ✓ ボックスの塗りだけが示す（背景で二重に示さない）。
/// ブランチの扱いに `削除` を選んだチェック済みの行は、行を離れても行の上にその印（失うものの色で描いたブランチ名と
/// 「ブランチも削除」）を残す——下部プレビューはカーソル行のぶんしか出ないので、どの行のブランチを消すかを
/// 実行前に一望できるようにする。
struct WorktreeCleanRow: View {
  @Bindable var model: WorktreeCleanModel
  let row: CleanRow
  var listFocused = true
  @Environment(\.localization) private var l10n
  @Environment(\.chromeFontResolver) private var fontResolver

  private var inUse: Bool { row.group == .inUse }
  /// まだ必要な事実が揃っていない行。**回転グリフが「まだ動いている」を語り**、減光しない
  /// ——静止＋減光の `inUse`（もう動かない／削除できない）と、動きと減光の 2 軸で分かれる。
  private var pending: Bool { !inUse && !row.isReady }
  private var cursor: Bool { model.cursorRow?.id == row.id }
  private var deletesBranch: Bool { model.showsBranchDeletion(row) }

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      if inUse {
        // inUse 行はボックス自体を描かず、同幅の空スペーサで名前の頭を揃える。
        Color.clear.frame(width: 13, height: 13)
      } else if pending {
        // 一覧のローディング行と同じ部品・同じ意味（まだ動いている）。
        StatusGlyphView(kind: .working, size: 10).frame(width: 13, height: 13)
      } else {
        CleanCheckbox(isOn: model.isChecked(row))
      }
      // 縮む順は meta → 右クラスタ → 名前（優先度 0 < 1 < 2）。**名前は行の識別子なので最後まで
      // 読める幅を保つ**——名前が潰れた行は、どの worktree の話なのかが読めず用をなさない。
      // どれも 1 行で末尾省略し、折り返さない。行の最小幅を提案幅より小さく保てないと、
      // 器のカードが窓を超えて広がる。
      fontResolver.text(row.name, base: Theme.Typography.workspaceName)
        .font(Font.theme.workspaceName)
        .foregroundStyle(cursor ? Color.theme.textPrimary : Color.theme.textSecondary)
        .lineLimit(1)
        .truncationMode(.tail)
        .layoutPriority(2)
      // meta 列はブランチ名だけ（パスは Branches の一覧が見せる）。
      HStack(spacing: Theme.Space.note) {
        fontResolver.text(row.meta, base: Theme.Typography.meta)
          .font(Font.theme.meta)
          .foregroundStyle(deletesBranch ? CleanTone.loss.foreground : Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.tail)
        if deletesBranch {
          Text(l10n.string(.worktreeCleanAlsoDeleteBranch))
            .font(Font.theme.sectionLabel)
            .foregroundStyle(CleanTone.loss.foreground)
            .lineLimit(1)
            .fixedSize()
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 5) {
        ForEach(row.chips) { WorktreeCleanChip(chip: $0) }
      }
      .layoutPriority(1)
    }
    .padding(.horizontal, 10)
    .frame(minHeight: WorktreePaletteRowFrame<EmptyView, EmptyView>.minHeight)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: Theme.Radius.row)
        .fill(fill)
    )
    .opacity(inUse ? 0.45 : 1)
    .contentShape(Rectangle())
    .onTapGesture { if !inUse && !pending { model.toggle(at: row.id) } }
    .id(row.id)
  }

  private var fill: Color {
    guard cursor else { return .clear }
    return listFocused ? Color.theme.selectionFill : Color.theme.plainPillFill
  }
}

/// 削除中・一部失敗の 1 行。**行頭のチェックがそのまま進捗になり**、レイアウトは選択画面と同一。
struct WorktreeCleanRunRow: View {
  let request: CleanDeleteRequest
  let state: CleanRunState
  /// 一部失敗画面でカーソルが指している失敗行か（`o` キーの対象）。
  let cursor: Bool
  /// 対処のボタン（`再試行` / `タブで開く`）を出すか。**削除中は出さない**——駆動中は再試行も `o` も
  /// 効かないので、効かない案内を残さない。
  let showsActions: Bool
  var onSelect: () -> Void = {}
  var onRetry: () -> Void = {}
  var onOpen: () -> Void = {}
  @Environment(\.localization) private var l10n
  @Environment(\.chromeFontResolver) private var fontResolver

  private var failure: CleanFailure? {
    if case .failed(let failure) = state { return failure }
    return nil
  }
  private var isRunning: Bool { state == .running }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      main
      if failure != nil { subline }
    }
    .contentShape(Rectangle())
    .onTapGesture { if failure != nil, showsActions { onSelect() } }
    .id(request.path)
  }

  private var main: some View {
    HStack(spacing: Theme.Space.step) {
      glyph
      fontResolver.text(
        (request.path as NSString).lastPathComponent, base: Theme.Typography.workspaceName
      )
      .font(Font.theme.workspaceName)
      .foregroundStyle(
        failure != nil || isRunning ? Color.theme.textPrimary : Color.theme.textSecondary
      )
      .lineLimit(1)
      .truncationMode(.tail)
      .layoutPriority(1)
      // meta 列が進捗のメッセージになる（選択画面のブランチ名と同じ位置・同じ字）。
      Text(message)
        .font(Font.theme.meta)
        .foregroundStyle(failure != nil ? CleanTone.danger.foreground : Color.theme.textMuted)
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 10)
    .frame(minHeight: WorktreePaletteRowFrame<EmptyView, EmptyView>.minHeight)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(CleanRowShape(topOnly: failure != nil).fill(rowFill))
    .opacity(isSpent ? 0.5 : 1)
  }

  /// まだ撃たれていない行（待機・中断で未実行）は減光する。
  private var isSpent: Bool { state == .pending || state == .skipped }

  private var rowFill: Color {
    if failure != nil { return CleanTone.danger.fill }
    return isRunning ? Color.theme.selectionFill : .clear
  }

  /// 生ログと対処（同じ赤帯を下へ続ける）。
  private var subline: some View {
    HStack(spacing: Theme.Space.step + Theme.Space.hair) {
      if let log = failure?.log, !log.isEmpty {
        Text(log)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      Spacer(minLength: 0)
      if showsActions {
        CleanCapsuleButton(
          text: l10n.string(.worktreeCleanRetry), active: true, dimmed: !cursor, action: onRetry)
        // worktree がもう無い行（ブランチ削除だけが落ちた）には開く先が無い。
        if failure?.step != .branch {
          let label = l10n.string(.worktreeCleanOpenTab)
          CleanCapsuleButton(
            text: cursor ? "o \(label)" : label, active: false, dimmed: !cursor,
            action: onOpen)
        }
      }
    }
    .font(Font.theme.meta)
    .padding(.top, Theme.Space.hair)
    .padding(.leading, 31)
    .padding(.trailing, 10)
    .padding(.bottom, 7)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(CleanRowShape(bottomOnly: true).fill(CleanTone.danger.fill))
  }

  /// 行頭 13px の枠に、進捗をそのまま描く。待機は**選んだときのチェックがそのまま残る**。
  @ViewBuilder private var glyph: some View {
    switch state {
    case .done:
      Text("✓")
        .font(Font.theme.chrome)
        .foregroundStyle(Color.theme.success)
        .frame(width: 13)
    case .failed:
      Text("✕")
        .font(Font.theme.chrome)
        .foregroundStyle(CleanTone.danger.foreground)
        .frame(width: 13)
    case .running:
      StatusGlyphView(kind: .working, size: 10).frame(width: 13)
    case .pending, .skipped:
      CleanCheckbox(isOn: true)
    }
  }

  private var message: String {
    switch state {
    case .pending:
      return l10n.string(
        request.deleteBranch && request.branch != nil
          ? .worktreeCleanRowPendingWithBranch : .worktreeCleanRowPending)
    case .skipped:
      return l10n.string(.worktreeCleanRowSkipped)
    case .running:
      return l10n.string(.worktreeCleanRowRunning)
    case .done(let branch, let pruned):
      guard let branch else {
        return l10n.string(pruned ? .worktreeCleanRowPruned : .worktreeCleanRowRemoved)
      }
      // ブランチも消したときは必ずその名前を出す。実体が無かった行でも、消したものを記録から落とさない。
      return l10n.format(
        pruned ? .worktreeCleanRowPrunedWithBranch : .worktreeCleanRowRemovedWithBranch, branch)
    case .failed(let failure):
      switch failure.step {
      case .dirty: return l10n.string(.worktreeCleanFailedDirty)
      case .operationInProgress: return l10n.string(.worktreeCleanFailedOperation)
      case .submoduleCommits(let count?):
        return l10n.plural(
          count, one: .worktreeCleanFailedSubmoduleCommitsOne,
          other: .worktreeCleanFailedSubmoduleCommitsOther)
      case .submoduleCommits(nil): return l10n.string(.worktreeCleanFailedSubmoduleUnverified)
      case .unreferencedCommits(let count?):
        return l10n.plural(
          count, one: .worktreeCleanFailedOwnCommitsOne, other: .worktreeCleanFailedOwnCommitsOther)
      case .unreferencedCommits(nil): return l10n.string(.worktreeCleanFailedOwnCommitsUnverified)
      case .inUse(.tab): return l10n.string(.worktreeCleanFailedTabOpen)
      case .inUse(.unsavedDocument): return l10n.string(.worktreeCleanFailedUnsavedDocument)
      case .inUse(.job): return l10n.string(.worktreeCleanFailedUsedByJob)
      case .worktree: return l10n.string(.worktreeCleanFailedWorktree)
      case .branch: return l10n.string(.worktreeCleanFailedBranch)
      }
    }
  }
}

/// カプセル。**下部プレビューの `残す` / `削除` と失敗行の対処ボタン、最新化の再試行ピルが共有する装飾**で、
/// 強調側は塗り・非強調側は線。枠の分で高さが動かないよう、塗り側にも透明の線を敷く。
struct CleanCapsule: View {
  let text: String
  let active: Bool
  var hovering = false

  var body: some View {
    Text(text)
      .foregroundStyle(foreground)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, 10)
      .padding(.vertical, Theme.Space.hair)
      .background(Capsule().fill(fill))
      .overlay(Capsule().strokeBorder(borderColor, lineWidth: Theme.Stroke.hairline))
  }

  private var foreground: Color {
    if hovering { return Color.theme.textPrimary }
    return active ? Color.theme.accentBright : Color.theme.textMuted
  }

  private var fill: Color {
    if active { return Color.theme.accentPrimary.opacity(hovering ? 0.24 : 0.16) }
    return hovering ? Color.theme.plainPillFill : .clear
  }

  private var borderColor: Color {
    if active { return hovering ? Color.theme.accentPrimary.opacity(0.55) : .clear }
    return Color.theme.borderInk.opacity(hovering ? 0.35 : 0.2)
  }
}

/// 押下可能な `CleanCapsule`。`dimmed` は非カーソル失敗行の減光で、ホバー中は解除する。
struct CleanCapsuleButton: View {
  let text: String
  let active: Bool
  var dimmed = false
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      CleanCapsule(text: text, active: active, hovering: hovering)
        .contentShape(Capsule())
    }
    .opacity(dimmed && !hovering ? Theme.Opacity.disabled : 1)
    .buttonStyle(WorktreeCleanPressedButtonStyle())
    .focusable(false)
    .onHover { hovering = $0 }
  }
}

/// 掃除のボタン共通の押下フィードバック（システム枠を付けず `Theme.Opacity.pressed` のみ適用）。
struct WorktreeCleanPressedButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .opacity(configuration.isPressed ? Theme.Opacity.pressed : 1)
  }
}

/// 行頭 13×13 のチェックボックス。選択画面と削除中の待機行が共有する。
struct CleanCheckbox: View {
  let isOn: Bool

  var body: some View {
    if isOn {
      RoundedRectangle(cornerRadius: 3.5)
        .fill(Color.theme.accentPrimary)
        .frame(width: 13, height: 13)
        .overlay(
          Text("✓")
            .font(Font.theme.paneSegment)
            .foregroundStyle(Color.theme.accentCheckStroke))
    } else {
      RoundedRectangle(cornerRadius: 3.5)
        .strokeBorder(Color.theme.borderInk.opacity(0.35), lineWidth: Theme.Stroke.hairline)
        .frame(width: 13, height: 13)
    }
  }
}

/// 失敗行のコンテナ。2 段目（生ログと対処）が続くときだけ角丸を上下で分け、1 枚の塗りに見せる。
struct CleanRowShape: Shape {
  var topOnly = false
  var bottomOnly = false

  func path(in rect: CGRect) -> Path {
    let radius = Theme.Radius.row
    return UnevenRoundedRectangle(
      topLeadingRadius: bottomOnly ? 0 : radius,
      bottomLeadingRadius: topOnly ? 0 : radius,
      bottomTrailingRadius: topOnly ? 0 : radius,
      topTrailingRadius: bottomOnly ? 0 : radius
    ).path(in: rect)
  }
}
