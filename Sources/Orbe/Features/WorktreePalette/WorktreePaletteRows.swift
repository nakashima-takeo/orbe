import SwiftUI

/// worktree パレットの一覧の行ビュー（`WorktreePaletteCard` から使う従属ビュー）。

/// 一覧の 1 行（見出し・item）。id は種類ごとに名前空間を分け、`scrollTo` の宛先が見出しの並び位置と item の
/// 平坦 index で衝突して空振りするのを防ぐ。
enum WorktreePaletteListRow: Identifiable {
  case header(sectionID: String, WorktreePaletteSection.Title)
  /// item は可視の平坦 index を持ち、選択・スクロールの単位になる。
  case item(Int, WorktreePaletteItem)

  var id: String {
    switch self {
    case .header(let section, _): return "header:\(section)"
    case .item(let index, _): return Self.itemID(index)
    }
  }

  static func itemID(_ index: Int) -> String { "item:\(index)" }

  static func rows(_ sections: [WorktreePaletteSection]) -> [WorktreePaletteListRow] {
    var out: [WorktreePaletteListRow] = []
    var index = 0
    for section in sections {
      if let title = section.title { out.append(.header(sectionID: section.id, title)) }
      for item in section.items {
        out.append(.item(index, item))
        index += 1
      }
    }
    return out
  }
}

/// 初回ロード中のプレースホルダ行（非対話・静的グレー）。寸法は一覧の行の envelope に一致させ、先頭グリフ列と
/// 名前の位置を、面の色のトークンで塗った小さな角丸の矩形で表す。`barWidth` を行ごとに変えて均一ブロックに見せない。
struct WorktreePaletteSkeletonRow: View {
  /// 待機中に並べる名前バー幅（行ごとに変え均一ブロックに見せない・要素数＝行数）。
  /// **一覧の初回ロードと、掃除の画面の分類待ちが共有する**——同じ「まだ何も分かっていない」を別の並びで描かない。
  static let widths: [CGFloat] = [260, 200, 300, 170, 240, 190, 220]

  let barWidth: CGFloat

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      RoundedRectangle(cornerRadius: Theme.Radius.sm)
        .fill(Color.theme.surface2)
        .frame(width: 10, height: 10)
        .frame(width: 14)
      RoundedRectangle(cornerRadius: Theme.Radius.sm)
        .fill(Color.theme.surface2)
        .frame(width: barWidth, height: 10)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 10)
    .frame(minHeight: WorktreePaletteRowFrame<EmptyView, EmptyView>.minHeight)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// 見出しの下や一覧の空きに出す注記。
struct WorktreePaletteEmptyNote: View {
  let text: String

  var body: some View {
    Text(text)
      .font(Font.theme.meta)
      .foregroundStyle(Color.theme.textMuted)
      .lineLimit(1)
      .truncationMode(.tail)
      .padding(.leading, 14 + Theme.Space.step)
      .padding(.horizontal, 10)
      .padding(.vertical, Theme.Space.hair)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// タグの色の役割。
enum WorktreePaletteTagTone {
  case accent, plain, success, working, waiting

  var foreground: Color {
    switch self {
    case .accent: Color.theme.accentPrimary
    case .plain: Color.theme.textSecondary
    case .success: Color.theme.success
    case .working: Color.theme.stateWorking
    case .waiting: Color.theme.stateWaiting
    }
  }

  var fill: Color {
    switch self {
    case .accent: Color.theme.tintAccent
    case .plain: Color.theme.plainPillFill
    case .success: Color.theme.tintSuccess
    case .working: Color.theme.tintWorking
    case .waiting: Color.theme.tintWaiting
    }
  }
}

/// 行の右のタグ（小さいピル）。
struct WorktreePaletteTag: View {
  let text: String
  let tone: WorktreePaletteTagTone

  var body: some View {
    Text(text)
      .font(Font.theme.sectionLabel)
      .foregroundStyle(tone.foreground)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, 6)
      .padding(.vertical, 1)
      .background(Capsule().fill(tone.fill))
  }
}

/// 一覧の行・左レールの項目の先頭グリフ。
struct WorktreePaletteGlyph: View {
  let kind: MarkGlyphKind
  let color: Color
  var width: CGFloat = 11

  var body: some View {
    MarkGlyph(kind: kind, width: width, color: color).frame(width: 14, height: 14)
  }
}

/// 一覧の 1 行。種別ごとにグリフ・名前・補足・右のタグを決め、骨格は `WorktreePaletteRowFrame` が持つ。
struct WorktreePaletteRow: View {
  let item: WorktreePaletteItem
  let selected: Bool
  /// 一覧を操作しているか（選択行の塗りの濃さが変わる）。
  let listFocused: Bool
  /// 作成・クイック作成の行に出すベースの名前（「ほか…」なら nil）。
  let baseName: String?
  /// 本体が既定ブランチを checkout している。
  let mainIsOnDefaultBranch: Bool
  /// 行タップ＝決定（release で発火する `onTapGesture`。押し込みでは実行されない）。
  let onTap: () -> Void
  /// ホバー開始＝選択の追従（決定は実行されない）。効くかどうかは入力モダリティで決まる（→ `ModalSelection`）。
  let onHoverEnter: () -> Void
  /// 作成・クイック作成の行の「<ベース> から」のクリック（ベースを選ぶ画面を開く）。
  let onPickBase: () -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    WorktreePaletteRowFrame(
      name: name, nameColor: nameColor, detail: detail, selected: selected,
      listFocused: listFocused, dashed: isQuickCreate, onTap: onTap, onHoverEnter: onHoverEnter,
      leading: { glyph }, trailing: { trailing })
  }

  private var isQuickCreate: Bool {
    if case .quickCreate = item.kind { return true }
    return false
  }

  private var name: String {
    switch item.kind {
    case .directory: l10n.string(.worktreePaletteThisDirectory)
    case .main(let main): main.branch ?? (main.path as NSString).lastPathComponent
    case .quickCreate: l10n.string(.worktreePaletteQuickCreate)
    case .create(let name): name
    case .branch(let branch): branch.name
    }
  }

  private var nameColor: Color {
    switch item.kind {
    case .quickCreate: Color.theme.accentBright
    case .branch(let branch) where branch.tier == .occupied: Color.theme.textSecondary
    default: Color.theme.textPrimary
    }
  }

  private var detail: String? {
    switch item.kind {
    case .directory(let path): tilde(path)
    case .main(let main):
      mainIsOnDefaultBranch
        ? "\(tilde(main.path)) · \(l10n.string(.worktreePaletteMainDefault))" : tilde(main.path)
    case .quickCreate: l10n.string(.worktreePaletteQuickCreateDetail)
    case .create: l10n.string(.worktreePaletteCreateDetail)
    case .branch(let branch):
      [branch.path.map(tilde), branch.relativeDate].compactMap { $0 }.joined(separator: " · ")
    }
  }

  @ViewBuilder private var glyph: some View {
    switch item.kind {
    case .directory:
      WorktreePaletteGlyph(kind: .repository, color: Color.theme.textSecondary, width: 10)
    case .main:
      WorktreePaletteGlyph(kind: .repository, color: Color.theme.textSecondary, width: 10)
    case .quickCreate, .create:
      WorktreePaletteGlyph(kind: .plus, color: Color.theme.accentPrimary, width: 9)
    case .branch(let branch):
      if case .remoteBranch = branch.destination {
        WorktreePaletteGlyph(kind: .remote, color: Color.theme.textMuted)
      } else {
        WorktreePaletteGlyph(kind: .branch, color: Color.theme.textMuted)
      }
    }
  }

  @ViewBuilder private var trailing: some View {
    HStack(spacing: 5) {
      switch item.kind {
      case .directory:
        EmptyView()
      case .main(let main):
        facts(status: main.status, sync: main.sync, pullRequest: main.pullRequest)
        WorktreePaletteTag(text: l10n.string(.worktreePaletteMainTag), tone: .plain)
        if main.isCurrent {
          WorktreePaletteTag(text: l10n.string(.worktreePaletteCurrentTag), tone: .accent)
        }
      case .quickCreate:
        baseButton
      case .create:
        baseButton
        WorktreePaletteTag(text: l10n.string(.worktreePaletteNewBranchTag), tone: .accent)
      case .branch(let branch):
        facts(status: branch.status, sync: branch.sync, pullRequest: branch.pullRequest)
        state(branch)
        if branch.isCurrent {
          WorktreePaletteTag(text: l10n.string(.worktreePaletteCurrentTag), tone: .accent)
        }
      }
    }
  }

  /// 未コミットの件数・upstream との差・PR（closed は出さない）。
  @ViewBuilder private func facts(
    status: GitWorktreeStatusCounts?, sync: WorktreeBranchSync?,
    pullRequest: WorktreeBranchPRSummary?
  ) -> some View {
    if let status, !status.isClean {
      WorktreePaletteTag(text: "±\(status.modified + status.untracked)", tone: .waiting)
    }
    if let sync { WorktreePaletteSyncPills(sync: sync) }
    switch pullRequest?.state {
    case .open?: WorktreePaletteTag(text: "#\(pullRequest?.number ?? 0)", tone: .plain)
    case .merged?:
      WorktreePaletteTag(text: "#\(pullRequest?.number ?? 0) merged", tone: .success)
    case .closed?, nil: EmptyView()
    }
  }

  /// tier の状態（タブの無い worktree は「作業途中」、タブで開いている worktree は agent の状態つきの「タブ中」）。
  @ViewBuilder private func state(_ branch: WorktreeBranchItem) -> some View {
    switch branch.tier {
    case .unoccupied:
      meta(l10n.string(.worktreePaletteWorkInProgress))
    case .notCheckedOut:
      EmptyView()
    case .occupied:
      switch branch.agentStateKind {
      case .working?:
        WorktreePaletteTag(text: "◌ " + l10n.string(.worktreePaletteInTab), tone: .working)
      case .waiting?:
        WorktreePaletteTag(text: "▪ " + l10n.string(.worktreePaletteInTab), tone: .waiting)
      default:
        meta(l10n.string(.worktreePaletteInTab))
      }
    }
  }

  /// 「<ベース> から」。押すとベースを選ぶ画面を開く（行の決定とは別に受ける）。
  private var baseButton: some View {
    let text =
      baseName.map { l10n.format(.worktreePaletteFromBase, $0) }
      ?? l10n.string(.worktreePaletteBaseOther)
    return Text(text)
      .font(Font.theme.meta)
      .foregroundStyle(Color.theme.textMuted)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, 5)
      .padding(.vertical, 1)
      .background(RoundedRectangle(cornerRadius: Theme.Radius.sm).fill(Color.theme.smallPillFill))
      .contentShape(Rectangle())
      .onTapGesture(perform: onPickBase)
  }

  private func meta(_ text: String) -> some View {
    Text(text)
      .font(Font.theme.meta)
      .foregroundStyle(Color.theme.textMuted)
      .lineLimit(1)
      .fixedSize()
  }

  private func tilde(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
  }
}

/// 行の骨格（先頭グリフ列＋名前＋補足＋右端）。一覧の行とベースを選ぶ画面の行が共有する。選択行は、一覧を
/// 操作していれば accent の淡塗り、左レールを操作していれば無彩の淡塗り。
struct WorktreePaletteRowFrame<Leading: View, Trailing: View>: View {
  static var minHeight: CGFloat { 28 }

  let name: String
  var nameColor = Color.theme.textPrimary
  let detail: String?
  let selected: Bool
  var listFocused = true
  /// 破線の枠（クイック作成の行）。
  var dashed = false
  let onTap: () -> Void
  let onHoverEnter: () -> Void
  @ViewBuilder let leading: () -> Leading
  @ViewBuilder let trailing: () -> Trailing
  @Environment(\.chromeFontResolver) private var fontResolver

  /// 要素の間隔は HStack の spacing でなく各要素の先頭の余白が担う——縮みきって幅 0 になった枠にも
  /// HStack は両側に spacing を入れるので、spacing に任せると畳んだ枠の位置で間隔が 2 倍に開く。
  var body: some View {
    let gap = Theme.Space.step
    return HStack(spacing: 0) {
      leading()
      // 行は割り当て幅を超えない。縮むのは名前・補足が先。
      TruncatingSlot(name, leading: gap) {
        fontResolver.text($0, base: Theme.Typography.workspaceName)
          .font(Font.theme.workspaceName)
          .foregroundStyle(nameColor)
      }
      .layoutPriority(1)
      if let detail, !detail.isEmpty {
        TruncatingSlot(detail, leading: gap) {
          fontResolver.text($0, base: Theme.Typography.meta)
            .font(Font.theme.meta)
            .foregroundStyle(Color.theme.textMuted)
        }
      }
      Spacer(minLength: gap)
      trailing()
        .layoutPriority(2)
    }
    .padding(.horizontal, 10)
    .frame(minHeight: Self.minHeight)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: Theme.Radius.row).fill(fill)
    )
    .overlay {
      if dashed {
        RoundedRectangle(cornerRadius: Theme.Radius.row)
          .strokeBorder(
            Color.theme.createDashBorder,
            style: StrokeStyle(lineWidth: Theme.Stroke.hairline, dash: [3, 2]))
      }
    }
    .padding(.vertical, dashed ? 2 : 0)
    .contentShape(Rectangle())
    .onTapGesture(perform: onTap)
    // ホバー開始のみ通知（終了では何もしない＝選択はその行に残り、キー操作で選んだときと同じ状態になる）。
    .onHover { if $0 { onHoverEnter() } }
  }

  private var fill: Color {
    guard selected else { return .clear }
    return listFocused ? Color.theme.selectionFill : Color.theme.plainPillFill
  }
}
