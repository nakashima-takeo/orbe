import AppKit
import SwiftUI

/// SwiftUI ルート（`window.contentView` の `NSHostingView`）が配置する受け渡し用の薄い橋。
/// 状態の所有は WindowController/AgentLauncher のまま。ここは「何をどこに置くか」だけを運ぶ。
///
/// ドメイン状態（`workspaces`/`activeWorkspace` 等）は意図的にここへ持ち上げない＝WindowController を
/// 命令的コーディネータとして残す。端末タブの view は AppKit を命令的に reparent するしかなく
/// （NSView 同一性依存の keep-alive・scrollback は declarative で表現不能＝NSViewRepresentable＋
/// Coordinator 境界そのもの）、chrome は `refreshChrome()` の Snapshot 投影で既に reactive。
/// 生ドメインを View に晒すと SwiftUI が AppKit 型（`WorkspaceTab` 等）へ結合し分離が悪化する。
@Observable final class AppShellModel {
  /// 前面 overlay の種別。`AppShell` が `.overlay` で対応する SwiftUI を compose する。
  enum Overlay {
    case none, languageSelect, workspacePalette, workspaceCreate, agentPalette, worktreePalette,
      settingsPalette, onboarding, updateChanges, attentionPalette,
      closedAgentsPalette, help, tabAddMenu, harnessModelPalette, harnessApprovalPolicyPalette,
      harnessSessionsPalette, harnessUsagePopover, harnessStashPopover

    /// 外からの入口（⌘⌘・メニューバーの権限ヒントなど）が差し替えてはならない画面。言語選択・
    /// オンボーディング・更新内容は、応えるまで前面に居続ける真のモーダル。画面を差し替えるのではなく閉じる入口は
    /// `AppShellModel.overlayMustStayOpen` を読む。
    var isModal: Bool {
      switch self {
      case .languageSelect, .onboarding, .updateChanges:
        true
      case .none, .workspacePalette, .workspaceCreate, .agentPalette, .worktreePalette,
        .settingsPalette, .attentionPalette, .closedAgentsPalette, .help, .tabAddMenu,
        .harnessModelPalette, .harnessApprovalPolicyPalette, .harnessSessionsPalette,
        .harnessUsagePopover, .harnessStashPopover:
        false
      }
    }

    /// ハーネスのカード直結ポップオーバーとして描く種別と、その配置の種別。
    var harnessPopoverKind: HarnessPopoverAnchorKind? {
      switch self {
      case .harnessModelPalette: .model
      case .harnessApprovalPolicyPalette: .approvalPolicy
      case .harnessSessionsPalette: .sessions
      case .harnessUsagePopover: .usage
      case .harnessStashPopover: .stash
      default: nil
      }
    }
  }

  /// 上段 chrome（ネイティブ SwiftUI `StatusRowView` の状態）。
  let statusModel: StatusRowModel
  /// 端末・エディターの器（`reconcileContent()` 専有）。
  let content: NSView
  /// アクティブ workspace の選択が空（タブが 0）か。true のとき content の地を端末が塗らないため、
  /// AppShell が baseFill（透過設定追従）で埋める（透過ウィンドウ越しにデスクトップが透けるのを防ぐ）。
  var contentIsEmpty = false
  /// 窓が main window か（WindowController が main の得失で書く）。false の間 chrome は退いた姿で描く。
  var windowIsMain = false
  /// 最前面固定の縁を出すか（WindowController が固定の状態を反映する）。
  var windowPinShown = false
  /// 最前面に固定した回数。増えた瞬間に縁を 1 回光らせる。
  var windowPinFlashToken = 0

  /// 前面 overlay の種別と、その描画状態（@Observable モデル）。提示元が立て下げる。
  /// タブ追加メニュー（モデルがある＝メニューが前面）とハーネスのポップオーバーのモデルは種別に結び、それぞれの種別を離れた時点で解放する。
  var overlay: Overlay = .none {
    didSet {
      if overlay != .tabAddMenu { tabAddMenu = nil }
      if overlay != .harnessModelPalette { harnessModelPalette = nil }
      if overlay != .harnessApprovalPolicyPalette { harnessApprovalPolicyPalette = nil }
      if overlay != .harnessSessionsPalette { harnessSessionsPalette = nil }
      if overlay != .harnessUsagePopover { harnessUsagePopover = nil }
      if overlay != .harnessStashPopover, let popover = harnessStashPopover {
        MainActor.assumeIsolated { popover.commitEditing() }
        harnessStashPopover = nil
      }
      if overlay.harnessPopoverKind == nil {
        harnessPopoverAnchor = nil
        harnessPopoverFallbackPlacement = .above
      }
      if overlay != oldValue { onOverlayChange?() }
    }
  }
  /// overlay の開閉・種別変化を 1 箇所で受け取る通知口。
  @ObservationIgnored var onOverlayChange: (() -> Void)?
  var languageSelect: LanguageSelectModel?
  var workspacePalette: WorkspacePaletteModel?
  var workspaceCreate: WorkspaceCreateModel?
  var agentPalette: AgentPaletteModel?
  var worktreePalette: WorktreePaletteModel?
  /// worktree パレットの非同期データ供給元（palette と寿命を揃える。dismiss で解放）。
  var worktreePaletteProvider: WorktreePaletteDataProvider?
  var settingsPalette: SettingsPaletteModel?
  var attentionPalette: AttentionPaletteModel?
  var closedAgentsPalette: ClosedAgentsPaletteModel?
  var onboarding: OnboardingModel?
  var help: HelpModel?
  var tabAddMenu: TabAddMenuModel?
  var harnessModelPalette: HarnessModelPaletteModel?
  var harnessApprovalPolicyPalette: HarnessApprovalPolicyPaletteModel?
  var harnessSessionsPalette: HarnessSessionsPaletteModel?
  var harnessUsagePopover: HarnessUsagePopoverModel?
  var harnessStashPopover: HarnessStashPopoverModel?
  /// 開いているハーネスのポップオーバーのアンカー（ウィンドウ座標）。`nil` は未取得（仮置きで描く）。
  var harnessPopoverAnchor: HarnessPopoverAnchorGeometry?
  /// アンカー未取得時の仮置きの配置（提示元の画面に合わせる）。
  var harnessPopoverFallbackPlacement: HarnessPopoverPlacement = .above
  /// アップデートの状態モデル（トースト層・変更内容シート・設定パレットが共有する唯一の情報源）。
  /// 提示元（WindowController）が起動時に据える。nil＝アップデート面なし（テスト等）。
  var update: UpdateState?

  init(statusModel: StatusRowModel, content: NSView) {
    self.statusModel = statusModel
    self.content = content
  }

  /// 前面の画面を外から閉じてはならないか——閉じてはならないのは、応えるまで前面に居る画面（`Overlay.isModal`）が
  /// 出ている間と、走っている作業の結果を前面の画面が受け取る間。
  /// メニューバーのクリックはキー操作と違い、その画面が焦点を握っていても届くので、画面を閉じる入口は必ずこれを読む。
  var overlayMustStayOpen: Bool {
    switch overlay {
    case .workspaceCreate: workspaceCreate?.isCloning == true
    case .worktreePalette: worktreePalette?.isBusy == true
    default: overlay.isModal
    }
  }

  /// 現在の overlay の入力欄へ focus を再確定する（各モデルの focusToken を進め、描画後に `@FocusState` を
  /// 立て直す）。overlay 遷移（overlay→overlay・overlay→端末）では去りゆくカードの TextField（field editor）
  /// teardown が次 runloop tick に走り、同期で当てた新しい focus を奪い返す。その次 tick でここを呼び、
  /// 遷移先 overlay の入力欄へ focus を取り戻して teardown に勝つ。`.none`（端末）は host（`focusSelection`）が担う。
  func focusCurrentOverlayField() {
    switch overlay {
    case .none: break
    case .languageSelect: languageSelect?.focus()
    case .workspacePalette: workspacePalette?.focus()
    case .workspaceCreate: workspaceCreate?.focus()
    case .agentPalette: agentPalette?.focus()
    case .worktreePalette: worktreePalette?.focus()
    case .settingsPalette: settingsPalette?.focus()
    case .attentionPalette: attentionPalette?.focus()
    case .closedAgentsPalette: closedAgentsPalette?.focus()
    case .onboarding: onboarding?.focus()
    case .updateChanges: update?.focusChanges()
    case .help: help?.focus()
    case .tabAddMenu: tabAddMenu?.focus()
    case .harnessModelPalette: MainActor.assumeIsolated { harnessModelPalette?.focus() }
    case .harnessApprovalPolicyPalette:
      MainActor.assumeIsolated { harnessApprovalPolicyPalette?.focus() }
    case .harnessSessionsPalette: MainActor.assumeIsolated { harnessSessionsPalette?.focus() }
    case .harnessUsagePopover: MainActor.assumeIsolated { harnessUsagePopover?.focus() }
    case .harnessStashPopover: MainActor.assumeIsolated { harnessStashPopover?.focus() }
    }
  }
}

/// アプリの SwiftUI ルート。上段 chrome（固定高・ネイティブ SwiftUI）＋下段 content を配置し、
/// 前面 overlay（パレット類・オンボーディング）を `.overlay` で重ねる。
/// content は既存 AppKit ビューを passthrough で内包する。
struct AppShell: View {
  @Bindable var model: AppShellModel
  /// 背景透過/ブラーのホルダー（WindowController 所有）。子孫 chrome 面へ Environment で配る。
  let translucency: ChromeTranslucency
  /// 状態アイコン上書きのホルダー（WindowController 所有）。エージェント状態面 3 箇所へ Environment で配る。
  let agentIconResolver: AgentIconResolver
  /// フォント割り当てのホルダー（WindowController 所有）。chrome 全面へ Environment で配る。
  let fontResolver: ChromeFontResolver
  /// 現在言語のホルダー（WindowController 所有）。chrome 全面へ Environment で配り、言語変更で一斉再描画する。
  let localization: LocalizationStore
  /// TopBar 設定歯車の隠しギミック制御（発動中のみオーバーレイ層をマウント）。
  @State private var gearGimmick = GearGimmickController()

  var body: some View {
    ZStack {
      // 最背面の装飾層。chrome 帯・パネル余白に glow をにじませる（端末面は不透明でこの上に載る）。
      BackgroundGlow()
      VStack(spacing: 0) {
        StatusRowView(model: model.statusModel)
          .frame(height: Chrome.barHeight)
          // 実窓の信号機を読むのは製品の殻だけ（見本系は既定値で描く）。
          .background(TrafficLightsProbe(model: model.statusModel))
        NSViewContainer(view: model.content)
          // 空のときのみ端末と同濃度の地で埋める（surface が無く BackgroundGlow も透過時は塗らないため）。
          // baseFill は effectiveOpacity 追従なので背景不透明度の設定変更にライブで従う。タブが載れば
          // contentIsEmpty=false で clear に戻り二重 veil を避ける。
          .background(model.contentIsEmpty ? translucency.baseFill : Color.clear)
      }
    }
    // アップデートの「準備完了」トースト（非モーダル・scrim なし）。モーダル overlay の下に置く
    // （パレット表示中はパレットが前）。Overlay enum に入れないのは modality を伴わないため。
    .overlay(alignment: .bottomTrailing) {
      if let update = model.update, update.toastVisible {
        UpdateToastView(state: update)
          .padding(Theme.Space.bar)
      }
    }
    // TopBar 設定歯車の長時間ホバー隠しギミック層（発動中のみ描画・クリック透過・パレット類より下）。
    .overlayPreferenceValue(TopBarSettingsAnchor.self) { anchor in
      GearGimmickOverlay(controller: gearGimmick, anchor: anchor)
    }
    // パレット・オンボーディング等のフルウィンドウ overlay はネイティブ SwiftUI で重ねる
    // （旧: hostingView へ NSView ファサードを addSubview）。
    .overlay { overlayView }
    // タブ追加メニューは連内「＋」の位置から置くので、タブ行が運ぶ anchor を読む層で重ねる。閉じている間は何も描かない。
    .overlayPreferenceValue(TabAddMenuAnchor.self) { anchors in
      if let menu = model.tabAddMenu {
        TabAddMenuLayer(model: menu, heading: tabAddMenuHeading, anchors: anchors)
      }
    }
    // 最前面固定は窓そのものの状態なので、その縁は暗幕やメニューよりも手前で全周に描く。
    .overlay {
      WindowPinOverlay(shown: model.windowPinShown, flashToken: model.windowPinFlashToken)
    }
    // タイトルバー非表示・fullSizeContentView の窓全面を占める（chrome が信号機帯まで届く）。
    // SwiftUI 既定のタイトルバー safe-area インセットを無効化し、chrome を窓最上段まで全面レイアウトする。
    .ignoresSafeArea()
    // BackgroundGlow・StatusRow・overlay の GlassPanel が背景透過/ブラーを読む単一注入点。
    .environment(\.chromeTranslucency, translucency)
    // エージェント状態面 3 箇所（タブ行・rollup・状態カウント表）が状態アイコン上書きを読む単一注入点。
    .environment(\.agentIconResolver, agentIconResolver)
    // chrome 全面（タブ・TopBar・パレット行）がフォント割り当てを読む単一注入点。
    .environment(\.chromeFontResolver, fontResolver)
    // chrome 全面が現在言語を読む単一注入点。言語変更でこの root と全子孫が再描画される。
    .environment(\.localization, localization)
    .environment(\.windowIsMain, model.windowIsMain)
    .environment(\.tabAddMenuOpen, model.overlay == .tabAddMenu)
    .environment(\.hasActiveOverlay, model.overlay != .none)
    .environment(\.gearGimmick, gearGimmick)
  }

  /// タブ追加メニューの見出しの名前。今のタブ行で選んでいるタブを含む連の名前を読む（開いた後の cd・ブランチの切り替えに追従する）。
  private var tabAddMenuHeading: String {
    let status = model.statusModel
    return status.strip.segmentIndex(of: status.selection).map { status.strip.segments[$0].name }
      ?? ""
  }

  @ViewBuilder private var overlayView: some View {
    switch model.overlay {
    case .none:
      EmptyView()
    case .languageSelect:
      if let m = model.languageSelect { LanguageSelectOverlay(model: m) }
    case .workspacePalette:
      if let palette = model.workspacePalette { PaletteOverlay(model: palette.render) }
    case .workspaceCreate:
      if let create = model.workspaceCreate { WorkspaceCreateOverlay(model: create) }
    case .agentPalette:
      if let palette = model.agentPalette { PaletteOverlay(model: palette.render) }
    case .worktreePalette:
      if let palette = model.worktreePalette { WorktreePaletteOverlay(model: palette) }
    case .settingsPalette:
      if let palette = model.settingsPalette { PaletteOverlay(model: palette.render) }
    case .attentionPalette:
      if let palette = model.attentionPalette { PaletteOverlay(model: palette.render) }
    case .closedAgentsPalette:
      if let palette = model.closedAgentsPalette { PaletteOverlay(model: palette.render) }
    case .onboarding:
      if let onboarding = model.onboarding { OnboardingOverlay(model: onboarding) }
    case .updateChanges:
      if let update = model.update { UpdateChangesOverlay(model: update) }
    case .help:
      if let help = model.help { HelpOverlay(model: help) }
    case .tabAddMenu:
      EmptyView()
    case .harnessModelPalette:
      if let palette = model.harnessModelPalette {
        harnessPopover(
          .model, onDismiss: { palette.onDismiss?() },
          content: { HarnessModelPopoverCard(model: palette, maxHeight: $0) })
      }
    case .harnessApprovalPolicyPalette:
      if let palette = model.harnessApprovalPolicyPalette {
        harnessPopover(
          .approvalPolicy, onDismiss: { palette.onDismiss?() },
          content: { HarnessApprovalPolicyPopoverCard(model: palette, maxHeight: $0) })
      }
    case .harnessSessionsPalette:
      if let palette = model.harnessSessionsPalette {
        harnessPopover(
          .sessions, onDismiss: { palette.onDismiss?() },
          content: { HarnessSessionsPopoverCard(model: palette, maxHeight: $0) })
      }
    case .harnessUsagePopover:
      if let popover = model.harnessUsagePopover {
        harnessPopover(
          .usage, onDismiss: { popover.onDismiss?() },
          content: { HarnessUsagePopoverCard(model: popover, maxHeight: $0) })
      }
    case .harnessStashPopover:
      if let popover = model.harnessStashPopover {
        harnessPopover(
          .stash, onDismiss: { popover.onDismiss?() },
          content: { HarnessStashPopoverCard(model: popover, maxHeight: $0) })
      }
    }
  }

  private func harnessPopover<Content: View>(
    _ kind: HarnessPopoverAnchorKind,
    onDismiss: @escaping () -> Void,
    @ViewBuilder content: @escaping (CGFloat) -> Content
  ) -> some View {
    HarnessAnchoredPopoverOverlay(
      kind: kind, anchor: model.harnessPopoverAnchor,
      topSafeInset: Chrome.barHeight + Theme.Space.step,
      fallbackPlacement: model.harnessPopoverFallbackPlacement,
      onDismiss: onDismiss, content: content)
  }
}

private struct WindowIsMainKey: EnvironmentKey {
  /// 未注入（見本系・別の SwiftUI の根）は前面の姿で描く。
  static let defaultValue = true
}

extension EnvironmentValues {
  /// 窓が main window か。macOS が信号機に色を付ける条件と同じで、key でなくても main なら前面の姿で描く。
  /// `AppShell` が根で注入し、上段とタブ行・グローが読む。
  var windowIsMain: Bool {
    get { self[WindowIsMainKey.self] }
    set { self[WindowIsMainKey.self] = newValue }
  }
}
