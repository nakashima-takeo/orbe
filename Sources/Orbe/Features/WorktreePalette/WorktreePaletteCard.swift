import AppKit
import SwiftUI

/// worktree パレットのカードの焦点の宛先。一覧とベースを選ぶ画面は入力欄、掃除と最新化は TextField を
/// 持たないのでカード全体（`WorktreePaletteCardKeyCapture`）が受ける。
enum WorktreePaletteFocus: Hashable {
  case field, card
}

/// worktree パレットのカード本体。ヘッダ（❯＋入力欄＋`⌘T`）→ 本体（左レール＋右ペイン）→ フッター。
/// 本体の高さは `min(422, 窓に収まる高さ)` の固定で、内容に合わせて伸び縮みしない。右ペインは画面ごとに
/// 中身が替わる——一覧（行＋下部プレビュー）・掃除（行＋下部プレビュー）・最新化の確認・ベースを選ぶ画面。
/// git の外では左レールと下部プレビューを出さず、「このディレクトリ」の 1 行だけをカード全幅に出す。
/// 外郭は `GlassPanel(.popup, radius 14)`。入力欄のある画面ではヘッダの `TextField` にキーを集約し、
/// ↑↓/⇥/⇧⇥/esc/↵ を横取りしてフォーカス逸脱を防ぐ（`PaletteCard`/`SearchField` の field モードと同パターン）。
struct WorktreePaletteCard: View {
  @Bindable var model: WorktreePaletteModel
  @Environment(\.localization) private var l10n
  /// カード全体の高さ上限（窓に収める。WorktreePaletteOverlay が窓高から算出して渡す）。
  let maxHeight: CGFloat
  @FocusState private var focus: WorktreePaletteFocus?
  /// ヘッダ＋フッターの実測高（本体の高さから差し引き、カードが窓を超えないようにする）。
  @State private var chromeHeight: CGFloat = 0

  /// 本体の基準の高さ。
  static let bodyHeight: CGFloat = 422

  /// 本体の実効高。窓が低ければ縮み、一覧が先に縮む（下部プレビューとフッターは残る）。
  private var bodyHeight: CGFloat {
    min(Self.bodyHeight, max(0, maxHeight - chromeHeight))
  }

  /// 入力欄が焦点を持つ画面。
  private var hasField: Bool { model.mode == .list || model.mode == .basePicker }

  /// git の外（左レールと下部プレビューを出さない小さいカード）。
  private var isDirectory: Bool {
    if case .directory = model.source { return true }
    return false
  }

  var body: some View {
    // 面/枠は popup 級（α.90・.10/.14）だが、worktree パレットの blur は panel 級（24px）・影は大型
    // フローティング（0 20 60）。level だけでは表せない組み合わせなので material/elevation を明示上書きする。
    GlassPanel(
      level: .popup, cornerRadius: 14, materialOverride: .hudWindow, elevationOverride: .panel
    ) {
      VStack(spacing: 0) {
        header
        divider
        if isDirectory {
          directoryList
        } else {
          HStack(spacing: 0) {
            WorktreePaletteRail(model: model)
            Rectangle().fill(Color.theme.surface1).frame(width: Theme.Stroke.hairline)
            VStack(spacing: 0) { rightPane }
              .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
          }
          .frame(height: bodyHeight)
        }
        divider
        footer
      }
    }
    .frame(maxHeight: maxHeight, alignment: .top)
    .onPreferenceChange(ChromeHeightKey.self) { chromeHeight = $0 }
    .modifier(WorktreePaletteCardKeyCapture(model: model, focus: $focus))
    // カード内のクリックで焦点を確定し直す（汎用 PaletteCard と同じ契約。行タップ・ボタンもこの契約に
    // 乗る）。宛先は画面が決める。
    .simultaneousGesture(TapGesture().onEnded { model.focus() })
    .onChange(of: model.focusToken, initial: true) {
      focus = hasField ? .field : .card
    }
  }

  /// ヘッダ／フッターの実測高を合算して chrome 高に集約する probe。
  private var chromeProbe: some View {
    GeometryReader { proxy in
      Color.clear.preference(key: ChromeHeightKey.self, value: proxy.size.height)
    }
  }

  private var divider: some View {
    Rectangle().fill(Color.theme.surface1).frame(height: Theme.Stroke.hairline)
  }

  // MARK: - ヘッダ（入力欄）

  /// 枠と ❯ は全画面共通。中身だけ切り替える。
  /// **入力欄は掃除 / 最新化でも mount したまま**幅 0・opacity 0 で隠す（`PaletteCard` が記録している罠と同じ——
  /// 焦点の宛先が同じ更新 pass で新規 mount されると SwiftUI は `@FocusState` を取りこぼし、
  /// first responder がカード全体に残ってキーが死ぬ）。ベースを選ぶ画面も同じ 1 本を使い回す。
  /// 掃除では入力欄を操作できなくし、打ってあった文字は出さずに減光したプレースホルダだけを出す（文字は保持し、
  /// 掃除を出ると戻る。掃除の一覧は絞り込まれない）。
  ///
  /// 要素の間隔は HStack の spacing でなく各要素の leading padding が運ぶ——幅 0 で隠した入力欄も
  /// spacing を両側で消費するので、spacing に任せると `❯` と中身の間が 2 倍に開く。
  private var header: some View {
    let gap = Theme.Space.step + Theme.Space.hair
    return HStack(spacing: 0) {
      Text("❯")
        .font(Font.theme.title)
        .foregroundStyle(Color.theme.accentPrimary)
      queryField
        .frame(maxWidth: hasField ? .infinity : 0)
        .padding(.leading, gap)
        .opacity(hasField ? 1 : 0)
        .allowsHitTesting(hasField)
      switch model.mode {
      case .list:
        Spacer(minLength: Theme.Space.step)
        keyCap("⌘T").padding(.leading, gap)
      case .basePicker:
        Spacer(minLength: Theme.Space.step)
        Text(l10n.string(.worktreeCleanBack))
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .fixedSize()
          .padding(.leading, gap)
      case .clean:
        Text(l10n.string(.worktreePaletteQueryPlaceholder))
          .font(Font.theme.title)
          .foregroundStyle(Color.theme.textMuted)
          .opacity(Theme.Opacity.disabled)
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        keyCap("⌘T").padding(.leading, gap)
      case .refresh:
        if let refresh = model.refresh { WorktreePaletteRefreshHeader(model: refresh) }
      }
    }
    .padding(.horizontal, Theme.Space.bar)
    .padding(.vertical, Theme.Space.beat)
    .background(chromeProbe)
  }

  /// 開いたキーのキーキャップ（右上の `⌘T`）。
  private func keyCap(_ text: String) -> some View {
    Text(text)
      .font(Font.theme.meta)
      .foregroundStyle(Color.theme.textMuted)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, Theme.Space.note)
      .padding(.vertical, Theme.Space.hair)
      .background(RoundedRectangle(cornerRadius: Theme.Radius.sm).fill(Color.theme.smallPillFill))
  }

  /// 入力欄。一覧では検索と新しいブランチ名、ベースを選ぶ画面ではベースの絞り込み。
  private var queryField: some View {
    TextField("", text: queryBinding)
      .textFieldStyle(.plain)
      .font(Font.theme.title)
      .foregroundStyle(Color.theme.textPrimary)
      // キャレット/選択色を accent に固定（ヘッダ ❯ プロンプトと同じ affordance。
      // 既定のシステムアクセント任せだと Orbe の配色から浮くため明示する）。
      .tint(Color.theme.accentPrimary)
      .focused($focus, equals: .field)
      // 純正 placeholder は色を指定できず IME 変換中も消えないため、共通モディファイアで muted 描画しつつ
      // marked text がある間は抑制する。
      .imePlaceholder(
        l10n.string(placeholderKey), showWhenEmpty: queryBinding.wrappedValue.isEmpty,
        focused: focus == .field, font: Font.theme.title, color: Color.theme.textMuted
      )
      .onChange(of: model.query) { model.onQueryChanged() }
      // 実行＝onSubmit（IME 変換確定の Enter では発火しない＝誤爆しない）。行タップと同じ決定 funnel。
      // 押し続けた ↵ のリピートでは確定しない（タスク画面〔⌘⇧X〕で ⌘↵ を押し始めて ⌘T に替わっても、押し続けたリピートで行を開かない）。
      .onSubmitIgnoringKeyRepeat { model.submit() }
      .onKeyPress { WorktreePaletteFieldKeys.handle(KeyInput($0), model: model) }
      .background(WorktreePaletteFieldCaretOnReturn(focus: focus))
  }

  /// 画面に応じた入力の行き先。一覧の入力ロック中（作成中・行が決まるまで保留した ↵ の待ち）は打鍵を握り潰す
  /// （focus は保持し、失敗後すぐ操作へ戻れる）。
  private var queryBinding: Binding<String> {
    if model.mode == .basePicker, let picker = model.basePicker {
      return Binding(get: { picker.query }, set: { picker.query = $0 })
    }
    return Binding(get: { model.query }, set: { if !model.isLocked { model.query = $0 } })
  }

  /// リポジトリの中では Issue・PR も探せることを言う。
  private var placeholderKey: L10nKey {
    if model.mode == .basePicker { return .worktreePaletteBaseQueryPlaceholder }
    return model.source.repository == nil
      ? .worktreePaletteQueryPlaceholder : .worktreePaletteRepoQueryPlaceholder
  }

  // MARK: - 右ペイン

  @ViewBuilder private var rightPane: some View {
    switch model.mode {
    case .list:
      if let bar = model.listSummary.chipBar {
        WorktreePaletteChipBarView(bar: bar) { filter in
          model.toggleFilter(filter)
        }
      }
      list
      WorktreePalettePreview(model: model)
        .contentShape(Rectangle())
        .onTapGesture { model.focusList() }
    case .clean:
      WorktreeCleanList(model: model.clean)
        .frame(maxHeight: .infinity, alignment: .top)
        .simultaneousGesture(TapGesture().onEnded { model.focusList() })
      if model.clean.phase == .selecting { WorktreeCleanPreview(model: model.clean) }
    case .refresh:
      if let refresh = model.refresh {
        WorktreePaletteRefreshList(
          model: refresh, onConfirm: { model.confirmRefresh($0) },
          onHover: { model.hoverRefresh($0) })
      }
    case .basePicker:
      if let picker = model.basePicker {
        WorktreeBasePickerList(model: picker, onConfirm: { model.confirmBasePick(at: $0) })
      }
    }
  }

  private var list: some View {
    ScrollViewReader { proxy in
      ScrollView {
        // 行は見えている分だけ生成する（件数が数百〜千を超えても ↑↓・打鍵の反応を保つ）。
        LazyVStack(alignment: .leading, spacing: 0) {
          if model.hasLoadedOnce {
            let rows = WorktreePaletteListRow.rows(model.visibleSections)
            ForEach(rows) { row in
              switch row {
              case .header(_, let title): sectionLabel(title, first: row.id == rows.first?.id)
              case .item(let index, let item): itemRow(index, item)
              }
            }
            gitHubNote
            if let count = model.listSummary.crossCategoryCount {
              WorktreePaletteCrossCategoryHint(count: count) {
                model.selectCategory(.all)
              }
            }
          } else {
            // 初回ロード（最初の rebuild）まで、候補行の形をした非対話プレースホルダで空フレームを埋める。
            ForEach(WorktreePaletteSkeletonRow.widths.indices, id: \.self) { index in
              WorktreePaletteSkeletonRow(barWidth: WorktreePaletteSkeletonRow.widths[index])
            }
          }
        }
        .padding(6)
      }
      // 本体の固定高の残りを一覧が受け、超過分は内部スクロールに回る（末尾の行まで確実に到達できる）。
      .frame(maxHeight: .infinity)
      .scrollIndicators(.automatic)
      .onChange(of: model.selected) { scrollToSelection(proxy) }
      .onChange(of: bodyHeight) { scrollToSelection(proxy) }
      .onAppear { scrollToSelection(proxy) }
    }
  }

  private func itemRow(_ index: Int, _ item: WorktreePaletteItem) -> some View {
    WorktreePaletteRow(
      item: item, selected: index == model.selected, listFocused: model.activePane == .list,
      baseName: model.selectedBaseChoice?.base == nil ? nil : model.selectedBaseChoice?.name,
      mainIsOnDefaultBranch: model.source.repository?.mainIsOnDefaultBranch == true,
      // 行タップ（release）＝決定。↵ と同じ funnel を通り、選択移動と実行が一体で行われる。
      onTap: {
        model.focusList()
        model.activate(at: index)
      },
      // ホバー開始＝選択の追従だけ（決定は実行されない）。
      onHoverEnter: { model.hoverSelect(index) },
      onPickBase: {
        model.focusList()
        model.pickBase(forRowAt: index)
      },
      now: model.openedAt, viewerLogin: model.source.repository?.gitHub.login,
      onOpenInBrowser: {
        if let item = item.gitHubItem { model.openInBrowser(item) }
      }
    )
  }

  /// Issues・PRs の一覧の場所の状態（スケルトン行か注記）。
  @ViewBuilder private var gitHubNote: some View {
    switch model.listSummary.gitHubNote {
    case .loading?:
      ForEach(WorktreePaletteSkeletonRow.widths.indices, id: \.self) { index in
        WorktreePaletteSkeletonRow(barWidth: WorktreePaletteSkeletonRow.widths[index])
      }
    case .some(let note):
      WorktreePaletteEmptyNote(text: note.text(l10n))
    case nil:
      EmptyView()
    }
  }

  /// git の外の 1 行（カード全幅・内容の高さ）。
  private var directoryList: some View {
    VStack(spacing: 0) {
      ForEach(Array(model.items.enumerated()), id: \.offset) { index, item in
        itemRow(index, item)
      }
    }
    .padding(6)
  }

  /// 選択行（平坦 index）を可視域へ追従させる。狭窓・多件数でも常にハイライトが見える。
  private func scrollToSelection(_ proxy: ScrollViewProxy) {
    proxy.scrollTo(WorktreePaletteListRow.itemID(model.selected))
  }

  /// セクション見出し（選択対象外・大文字・極小・letterSpacing 1・muted）。
  private func sectionLabel(_ title: WorktreePaletteSection.Title, first: Bool) -> some View {
    Text(sectionTitle(title).uppercased())
      .font(Font.theme.sectionLabel)
      .tracking(Theme.Typography.trackingLabel)
      .foregroundStyle(Color.theme.textMuted)
      .padding(.top, first ? 3 : 7)
      .padding(.horizontal, 10)
      .padding(.bottom, 3)
  }

  private func sectionTitle(_ title: WorktreePaletteSection.Title) -> String {
    switch title {
    case .newBranch: "New branch"
    case .branches(let repository): "Branches · \(repository)"
    case .issues: "Issues"
    case .pullRequests: "Pull requests"
    }
  }

  // MARK: - フッター

  @ViewBuilder private var footer: some View {
    switch model.mode {
    case .list, .clean:
      WorktreePaletteFooter(model: model)
        .background(chromeProbe)
    case .refresh:
      if let refresh = model.refresh {
        WorktreePaletteRefreshFooter(model: refresh, targetName: model.selectedTargetName)
          .background(chromeProbe)
      }
    case .basePicker:
      if let picker = model.basePicker {
        WorktreeBasePickerFooter(model: picker)
          .padding(.horizontal, Theme.Space.bar)
          .padding(.vertical, Theme.Space.step + Theme.Space.hair)
          .background(chromeProbe)
      }
    }
  }
}

/// 焦点がカード（掃除・最新化）から入力欄へ戻ったとき、キャレットを末尾に置く——打ってあった文字の続きを打つため。
/// AppKit は焦点が入った入力欄を全選択するので、焦点の反映後に field editor でキャレットを置き直す。
/// `TextField(selection:)` の束縛で宣言しないのは、入力欄が一覧とベースを選ぶ画面で中身を差し替えて使い回すため——
/// 束縛に残った選択が、差し替えた後の中身へ適用し直される。
private struct WorktreePaletteFieldCaretOnReturn: NSViewRepresentable {
  let focus: WorktreePaletteFocus?

  func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }

  func updateNSView(_ nsView: NSView, context: Context) {
    defer { context.coordinator.last = focus }
    guard context.coordinator.last == .card, focus == .field else { return }
    (nsView.window?.firstResponder as? NSTextView)?.moveToEndOfDocument(nil)
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  final class Coordinator { var last: WorktreePaletteFocus? }
}

#if DEBUG
  #Preview("worktree パレット — sample") {
    let model = WorktreePaletteModel()
    model.setTargets(
      agents: [ResolvedAgent(command: "claude", source: .detected(path: "/usr/bin/claude"))],
      defaultCommand: "claude")
    model.setSource(.designSample)
    return ZStack {
      BackgroundGlow()
      WorktreePaletteOverlay(model: model)
    }
    .frame(width: 820, height: 620)
  }

  #Preview("worktree パレット — skeleton") {
    let model = WorktreePaletteModel()
    model.setTargets(
      agents: [ResolvedAgent(command: "claude", source: .detected(path: "/usr/bin/claude"))],
      defaultCommand: "claude")
    return ZStack {
      BackgroundGlow()
      WorktreePaletteOverlay(model: model)
    }
    .frame(width: 820, height: 620)
  }
#endif
