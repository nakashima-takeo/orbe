import AppKit
import SwiftUI

/// chrome 全体の寸法トークン（TopBar 28＋TabBar 28 の 2 段）。散在させず一箇所で持つ。
enum Chrome {
  // 上段（TopBar）。標準タイトルバー高に合わせ、信号機を帯の縦中央へ置いて上下余白を対称化する。
  static let headerHeight: CGFloat = 28
  static let tabRowHeight: CGFloat = 28  // 下段（セグメント形タブ行）
  static let barHeight: CGFloat = headerHeight + tabRowHeight
  static let leftColumn: CGFloat = 80  // 信号機ボタンを避ける左の柱
  static let edgePad: CGFloat = 16  // TopBar の通常左余白（信号機不在時）
  static let headerTrailingPad: CGFloat = 6  // TopBar の右余白（角寄せ）
  static let tabRowPadY: CGFloat = 3  // タブ行の上下余白
  static let tabGap: CGFloat = 5  // セグメント間
  // タブ行の左右端の余白。端の隙間はセグメント間と同じリズムなので tabGap から導く。
  static let tabRowPadX: CGFloat = tabGap
  static let tabHeight: CGFloat = tabRowHeight - tabRowPadY * 2  // セグメント高（行 fill）
  static let tabMaxWidth: CGFloat = 140  // セル 1 枚の上限。超える名前は省略記号で切り詰め
  // セル 1 枚の床。数文字＋省略記号が読める幅。短い名前でもこれを下回らず、shrink もここで止めて
  // 以降は横スクロールへ回す。
  static let tabMinWidth: CGFloat = 40
  // インライン改名の編集セルの下限幅（数語を打てる幅）。shrink 床（40）だと打てないため View 側で上書きする。
  static let tabEditFloor: CGFloat = 120
}

extension View {
  /// タブ行の殻（§5.1 TabBar）: 上下 tabRowPadY・左右 tabRowPadX の余白、行高、地 tabRowBg。
  /// 実行の行と #Preview / gallery が同じ殻で描く。
  func tabRowShell() -> some View {
    padding(.vertical, Chrome.tabRowPadY)
      .padding(.horizontal, Chrome.tabRowPadX)
      .frame(height: Chrome.tabRowHeight)
      // ShapeStyle 版 background は既定で safe area へ自動拡張する。実窓（fullSizeContentView）では
      // タイトルバー帯の safe area が行を貫くため、拡張を止めないと帯が TopBar まで覆う。
      .background(Color.theme.tabRowBg, ignoresSafeAreaEdges: [])
  }
}

/// 最上段 chrome をネイティブ SwiftUI で描く（TopBar＋TabBar・§5.1）。
/// 上段=現在地（workspace 名・build-id・焦点の面の現在地、左）とステータスストリップ（右端）、テキストは
/// 信号機の縦中央へ整列・背景は透明（最背面の BackgroundGlow が見える）。下段=全幅セグメント形タブ行
/// （地 tabRowBg・同 worktree のタブを連ねた DSTabSegment・選んでいるタブの連の右端の連内「＋」・shrink＋横スクロール・
/// 末尾の `worktree` ボタン）。
/// 罫線は持たない（tabRowBg の濃度差が境界）。背景に窓ドラッグ（タブ/ボタンのクリックは奪わない）。
/// 窓が main でない間は文字とタブを退いた姿で描く（状態グリフの色は保つ）。
struct StatusRowView: View {
  @Bindable var model: StatusRowModel
  @Environment(\.chromeTranslucency) private var translucency
  @Environment(\.agentIconResolver) private var iconResolver
  @Environment(\.localization) private var l10n
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.windowIsMain) private var windowIsMain
  @Environment(\.tabAddMenuOpen) private var tabAddMenuOpen
  // 寸法計算（StatusRowView+Metrics）が同じ resolver で幅を測るため internal。
  @Environment(\.chromeFontResolver) var fontResolver

  /// タップ（切替）と掴み（並び替え）を分ける最小移動量。閾値未満の操作は DSTab の tap が担う。
  /// 並び替えジェスチャは `StatusRowView+Reorder.swift`。
  let dragActivation: CGFloat = 6

  // ドラッグ並び替えの掴み状態（遷移は `DragState` に閉じる）。commit-on-drop のためデータは触らない。
  @State var dragState = DragState()
  private var drag: DragSession? { dragState.session }

  var body: some View {
    ZStack(alignment: .topLeading) {
      // 背景＝窓ドラッグ面。1クリックは window.performDrag で Window Server へ委譲（Space 切替等に参加）、
      // ダブルクリックは AppleActionOnDoubleClick を読んで zoom/miniaturize を明示実行（システム設定準拠）。
      // タブ/ボタンは前面で自前の tap を持つため、空き領域のドラッグ/ダブルクリックだけを拾う。
      WindowDragArea()
      VStack(spacing: 0) {
        topRow.frame(height: Chrome.headerHeight)
        bottomRow
      }
    }
    // 透過時は端末と同濃度の veil を敷く（不透明時は clear＝最背面 BackgroundGlow の glow を透かす現行）。
    .background(translucency.additiveBase)
  }

  // MARK: - 上段（TopBar）

  /// 上段の左余白と縦シフト。信号機が chrome の上にあれば信号機ぶんの柱を空けて縦中央を close へ寄せ
  /// （ずれ幅が行高を食いうるため ±4 に clamp）、無ければ通常余白・シフト 0。
  private var headerLayout: (leading: CGFloat, yShift: CGFloat) {
    switch model.trafficLights {
    case .absent:
      return (Chrome.edgePad, 0)
    case .over(let centerY):
      return (Chrome.leftColumn, min(max(centerY - Chrome.headerHeight / 2, -4), 4))
    }
  }

  /// 信号機の在否が変わったときの柱の開閉（フルスクリーン遷移の終端で 80⇄16pt 動く）を滑らかにする。
  /// `over` のまま縦位置だけが動く probe の読み直しはこの拍に乗せず、即座に反映する。
  /// Reduce Motion では在否の変化も即座に切り替える（状態グリフと同流儀）。
  private var headerLayoutAnimation: Animation? {
    guard !reduceMotion else { return nil }
    let (p1, p2) = Theme.Motion.easing
    return .timingCurve(p1.x, p1.y, p2.x, p2.y, duration: Theme.Motion.base)
  }

  // 左＝現在地（workspace 名→build-id→焦点の面の現在地 の粗→細）、右端＝ステータスストリップ。
  // 中央は空（窓ドラッグ面）。幅が足りない時は現在地から縮む（workspace 名・build-id は layoutPriority、
  // ストリップは fixedSize で保護）。
  private var topRow: some View {
    HStack(spacing: Theme.Space.beat) {
      fontResolver.text(model.workspace, base: Theme.Typography.chrome)
        .font(Font.theme.chrome)
        .foregroundStyle(windowIsMain ? Color.theme.textPrimary : Color.theme.textMuted)
        .lineLimit(1)
        .layoutPriority(1)
      if let buildId = model.buildId {
        Text(buildId)
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .layoutPriority(1)
      }
      if !model.location.isEmpty {
        // 断片ごとの Text を 1 本に連結する（省略は全体で 1 回、末尾側を残す）。
        model.location.map { part in
          fontResolver.text(part.text, base: Theme.Typography.meta)
            .foregroundStyle(locationColor(part.tone))
        }
        .reduce(Text(verbatim: ""), +)
        .font(Font.theme.meta)
        .lineLimit(1)
        .truncationMode(.head)  // パスは末尾側を残す
      }

      Spacer(minLength: Theme.Space.beat)

      if !model.rollup.isEmpty {
        // クリックで Attention パレット。見た目は変えない（hover 装飾は足さない）。
        StatusRollupView(rollup: model.rollup, receded: !windowIsMain)
          .fixedSize()
          .contentShape(Rectangle())
          .onTapGesture { model.onAttentionTap() }
      }

      TopBarSettingsButton(
        tooltip: l10n.string(.chromeSettingsTooltip), windowIsMain: windowIsMain,
        onTap: model.onOpenSettings)
    }
    .padding(.leading, headerLayout.leading)
    .padding(.trailing, Chrome.headerTrailingPad)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .offset(y: headerLayout.yShift)
    .animation(headerLayoutAnimation, value: model.trafficLights.isOverChrome)
  }

  /// 現在地の断片の色。退いた姿では強弱を保ったまま一段沈める（`accent` は `text` と同じ段へ沈め、色相を外す）。
  private func locationColor(_ tone: LocationPart.Tone) -> Color {
    switch (tone, windowIsMain) {
    case (.dim, true): Color.theme.textMuted
    case (.text, true): Color.theme.statusText
    case (.accent, true): Color.theme.accentBright
    case (.dim, false): Color.theme.textMutedInactive
    case (.text, false), (.accent, false): Color.theme.textMuted
    }
  }

  // MARK: - 下段（セグメント形タブ行・全幅）

  private var bottomRow: some View {
    HStack(spacing: Chrome.tabGap) {
      if let home = model.home {
        homeCell(home)
        Rectangle().fill(Color.theme.tabDivider).frame(width: Theme.Stroke.hairline)
      }
      tabStrip
    }
    .tabRowShell()
  }

  /// Home の固定セル。並びの外に置くので、横スクロールでも動かない。選ぶ以外の操作は付けない。
  private func homeCell(_ name: String) -> some View {
    DSTabSegment {
      DSTab(
        title: name, active: model.selection == .home, mark: .home,
        padX: Theme.Layout.homeCellPadX, action: model.onSelectHome, receded: !windowIsMain
      )
      .frame(width: homeCellWidth(name))
    }
  }

  /// セル・セグメント構造・幅はすべて 1 回の body 評価で読んだ `strip` から出す。入れ子 ForEach の
  /// 子は捕捉した値だけを辿り、model の配列を index で引かない（集合と構造が別々に更新される窓を持たない）。
  /// 連内「＋」を置く連も、同じ評価で読んだ `strip` と `selection` から導く。
  private var tabStrip: some View {
    GeometryReader { geo in
      let strip = model.strip
      let plusSegment = strip.segmentIndex(of: model.selection)
      let worktreeWidth = worktreeButtonWidth()
      let available = geo.size.width
      let widths = tabWidths(
        strip, available: available,
        accessories: StatusTabLayout.Accessories(
          plusSegment: plusSegment, trailingWidth: worktreeWidth))
      ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: Chrome.tabGap) {
            ForEach(strip.segments.indices, id: \.self) { s in
              let segment = strip.segments[s]
              let grabbed = drag.flatMap { $0.source == .segment(s) ? $0 : nil }
              DSTabSegment(
                kind: segment.isGroup
                  ? .group(colorIndex: segment.colorIndex) : .single
              ) {
                if segment.isGroup {
                  DSSegmentBar(colorIndex: segment.colorIndex)
                    .gesture(
                      dragGesture(
                        .segment(s), widths: widths, segments: strip.ranges,
                        plusSegment: plusSegment))
                }
                ForEach(segment.cells) { cell in
                  // 2 枚以上の連ではセルを掴む。単独タブはセルがセグメントそのもの（境界へ落とす）。
                  tabCell(cell, divided: segment.isGroup, width: widths[cell.index])
                    .gesture(
                      dragGesture(
                        segment.isGroup ? .tab(cell.index) : .segment(s), widths: widths,
                        segments: strip.ranges, plusSegment: plusSegment),
                      including: model.editingIndex == cell.index ? .subviews : .all)
                }
                if s == plusSegment {
                  DSSegmentPlus(open: tabAddMenuOpen, action: model.onOpenTabAddMenu)
                    .anchorPreference(key: TabAddMenuAnchor.self, value: .bounds) {
                      TabAddMenuAnchor(plus: $0)
                    }
                }
              }
              // 掴んだセグメントは指に追従（slot は残す＝commit-on-drop）・前面へ・わずかに透かして浮きを示す。
              .offset(x: grabbed?.translation ?? 0)
              .zIndex(grabbed == nil ? 0 : 1)
              .opacity(grabbed == nil ? 1 : 0.85)
            }
            StatusWorktreeButton(width: worktreeWidth, action: model.onOpenWorktreePalette)
          }
          .frame(minWidth: available, alignment: .leading)
          .frame(height: Chrome.tabHeight)
          // 挿入キャレット（離せばここに入る）。隣接タブはずらさない。
          .overlay(alignment: .leading) {
            if let drag {
              Rectangle()
                .fill(Color.theme.accentBright)
                .frame(width: 2, height: Chrome.tabHeight)
                .offset(x: Self.insertionCaretX(drag))
                .allowsHitTesting(false)
            }
          }
        }
        // グループの枠は器の外側 1px の描画のはみ出し。ScrollView 自前のクリップは viewport ちょうどで
        // これを切るので、クリップを外し、枠ぶんだけ広げた矩形で自分でクリップする。
        .scrollClipDisabled()
        .clipShape(Rectangle().inset(by: -DSTabSegmentMetrics.frameOutset))
        .transformAnchorPreference(key: TabAddMenuAnchor.self, value: .bounds) {
          $0.viewport = $1
        }
        .onChange(of: model.selection) { _, new in
          if case .tab(let i) = new { proxy.scrollTo(i, anchor: .center) }
        }
        // 編集開始時、編集タブが横スクロール域外でも可視域へ入れる。
        .onChange(of: model.editingIndex) { _, new in
          if let n = new { proxy.scrollTo(n, anchor: .center) }
        }
        .onChange(of: model.strip.dragStructure) { _, _ in
          // 掴み中にタブ集合・順序・連構造が変わったら（shell exit・cd 再判定等）掴み状態を破棄する。
          // 凍結した幾何が実体とずれ、掴んでいた View は構造ごと消えて onEnded が来ない。
          dragState.discard()
          if case .tab(let i) = model.selection { proxy.scrollTo(i, anchor: .center) }
        }
        // 連内「＋」が別の連へ移ると、凍結した幾何と実物が「＋」の幅だけずれる。
        .onChange(of: plusSegment) { _, _ in dragState.discard() }
        // 増えたセルを幅 0 で置いた描画の後に伸ばし始める。
        .onChange(of: strip.tabIds) { _, ids in growArrival(in: ids) }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: Chrome.tabHeight)
  }

  private func growArrival(in ids: [Int?]) {
    guard let arrival = model.arrival, arrival.progress == 0, ids.contains(arrival.tabId) else {
      return
    }
    let (p1, p2) = Theme.Motion.easing
    withAnimation(
      .timingCurve(p1.x, p1.y, p2.x, p2.y, duration: Theme.Motion.homeTabArrival)
    ) {
      model.arrival?.progress = 1
    } completion: {
      if model.arrival?.tabId == arrival.tabId { model.arrival = nil }
    }
  }

  /// セル 1 枚（DSTab）に app 層の配線（選択・中クリック・改名・コンテキストメニュー・掴み中の追従）を付ける。
  private func tabCell(_ cell: TabStrip.Cell, divided: Bool, width: CGFloat) -> some View {
    let i = cell.index
    // メニューが開いている間にタブ集合が変わっても、右クリックした時点のタブを指し続ける。
    let tabId = cell.tabId
    let isEditing = model.editingIndex == i
    let grabbed = drag.flatMap { $0.source == .tab(i) ? $0 : nil }
    let growth = model.arrival.flatMap { $0.tabId == tabId ? $0.progress : nil } ?? 1
    return DSTab(
      title: displayTitle(cell), active: model.selection == .tab(i), stateGlyph: cell.glyph,
      stateSymbol: cell.glyph.flatMap { iconResolver.symbol(for: $0) },
      action: { model.onSelect(i) },
      onMiddleClick: { model.onCloseTab(i) },
      divided: divided,
      receded: !windowIsMain,
      editing: isEditing,
      editingText: $model.editingText,
      editFocusToken: model.editFocusToken,
      editPlaceholder: model.editingPlaceholder,
      onSubmit: { model.onCommitRename(model.editingText) },
      onCancel: { model.onCancelRename() }
    )
    .contextMenu {
      Button(l10n.string(.tabMenuResetAgentState)) {
        if let tabId { model.onResetAgentState(tabId) }
      }
      .disabled(!cell.canResetAgentState || tabId == nil)
    }
    .frame(width: width)
    .frame(width: width * growth, alignment: .leading)
    .clipped()
    // 掴んだセルは指に追従（セグメントの中に収める）・前面へ・わずかに透かして浮きを示す。
    .offset(x: grabbed.map(Self.cellOffset) ?? 0)
    .zIndex(grabbed == nil ? 0 : 1)
    .opacity(grabbed == nil ? growth : 0.85)
    .id(i)  // scrollTo(選んでいるタブ) は平坦 index
  }
}

/// 行の末尾の `worktree` ボタン（破線枠・地なし）。ポインタが乗っている間は地と枠と文字を強調する。
/// 文字 `worktree` は訳さない。幅は `StatusRowView.worktreeButtonWidth()` が測った値。
private struct StatusWorktreeButton: View {
  let width: CGFloat
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Radius.sm)
    HStack(spacing: StatusRowView.worktreeButtonSpacing) {
      MarkGlyph(kind: .branch, width: StatusRowView.worktreeGlyphSize, color: foreground)
      Text(verbatim: StatusRowView.worktreeButtonLabel)
        .font(Font.theme.chrome)
        .foregroundStyle(foreground)
        .lineLimit(1)
    }
    .frame(width: width, height: Chrome.tabHeight)
    .background(shape.fill(hovering ? Color.theme.hoverFill : Color.clear))
    .overlay(
      shape.strokeBorder(
        hovering ? Color.theme.accentPrimary.opacity(0.5) : Color.theme.createDashBorder,
        style: StrokeStyle(lineWidth: Theme.Stroke.hairline, dash: [3, 3]))
    )
    .contentShape(Rectangle())
    .onTapGesture(perform: action)
    .onHover { hovering = $0 }
  }

  private var foreground: Color {
    hovering ? Color.theme.textPrimary : Color.theme.textSecondary
  }
}

/// 窓ドラッグ面（Ghostty `WindowDragView` 同型）。1クリックは `window.performDrag(with:)` で
/// Window Server へドラッグを委譲し（Space 切替・スナップ等に参加）、ダブルクリックは
/// `AppleActionOnDoubleClick`（システム設定）を読んで zoom / miniaturize を明示実行する。
/// 透明で、タブとボタンは前面にあるため tap を奪わない。
private struct WindowDragArea: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView { DragView() }
  func updateNSView(_ nsView: NSView, context: Context) {}

  private final class DragView: NSView {
    override func mouseDown(with event: NSEvent) {
      if event.type == .leftMouseDown, event.clickCount == 1 {
        window?.performDrag(with: event)
      } else if event.clickCount >= 2 {
        handleDoubleClick()
      } else {
        super.mouseDown(with: event)
      }
    }

    /// タイトルバーのダブルクリック挙動。システム設定 `AppleActionOnDoubleClick` 準拠。
    private func handleDoubleClick() {
      switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
      case "Minimize": window?.miniaturize(nil)
      case "None": break
      default: window?.zoom(nil)  // Maximize もしくは未設定（既定の zoom）
      }
    }
  }
}
