import AppKit
import GhosttyKit
import SwiftUI

/// 1 ウィンドウを所有し、複数の workspace を束ねる。
/// workspace = 名前付きコンテナ（root path ＋ 複数タブ）。各タブは端末 surface 1 枚
/// （TerminalTab）。非アクティブ workspace の TerminalTab はオブジェクトとして
/// 保持され続け、配下 surface は生きたまま（keep-alive）。
/// 構成はディスクに永続化し、起動時に復元する（WorkspacePersistence）。
final class WindowController: NSObject, NSWindowDelegate {
  let window: OrbeWindow
  // chrome（StatusRow）の状態。WindowController が所有して更新する（読みは同モジュールのテストも使う）。
  let statusModel: StatusRowModel
  // パレット提示の拡張（WindowController+Palette）も握るため internal。
  let model: AppShellModel
  let browserSession: BrowserSession
  let browserView: BrowserLayerView
  let browserAppleHandoffPublisher = WindowController.makeBrowserAppleHandoffPublisher()
  var browserMode: BrowserMode = .closed
  /// overlay・改名欄から戻す先がブラウザ層かを記憶する（見た目の焦点判定には使わない）。
  var browserWasFocused = false
  var browserLiveRootCache: [UUID: (raw: String, canonical: String)] = [:]
  /// SwiftUI ルート（`AppShell`）を載せる NSHostingView（overlay は `AppShell` の `.overlay` で compose）。
  private let hostingView: ChromeHostingView
  // ドメイン/セッション状態（workspaces/activeWorkspace）の所有者。配列の CRUD・index 演算は
  // すべてここへ委譲し、WindowController は NSView 副作用と chrome 投影のコーディネータに徹する。
  let store: SessionStore
  // chrome 各面（StatusRow・パレットのカード・端末上に浮く検索バー／補完 popup）へ背景透過/ブラーを
  // 届ける観測可能ホルダー。
  // 値は syncWindowOpacity と同一 tick で更新し、各 NSHostingView root へ Environment 注入する。
  let chromeTranslucency = ChromeTranslucency()
  // エージェント状態面 3 箇所へ状態アイコン上書きを届ける観測可能ホルダー。値は applyActiveWorkspaceConfig が
  // 実効設定（agentStateIcons）から同一 tick で更新し、各 NSHostingView root へ Environment 注入する。
  let agentIconResolver = AgentIconResolver()
  // chrome 全域のフォント割り当て（絵文字 Noto/Apple・タブタイトルフォント）を届ける観測可能ホルダー。
  // 値は applyActiveWorkspaceConfig が実効設定から同一 tick で更新し、各 NSHostingView root へ注入する。
  let fontResolver = ChromeFontResolver()
  // エディター面のサイドバーの幅と開閉。アプリ全体で 1 つ（連・workspace をまたいで同じ）で、
  // app-state から起こして各連の面へ配る。
  let editorSidebar = MainActor.assumeIsolated { EditorSidebarState.loaded() }
  // 現在の UI 言語ホルダー。起動時に app-state の preferredLanguage（未設定は OS 追従）で解決し、
  // NSHostingView root（AppShell）へ Environment 注入する。言語変更は初回言語画面と
  // 設定パレットの言語行が行い、@Observable 経由で全 chrome を一斉再描画する。
  let localization = LocalizationStore(
    language: Language(rawValue: AppStatePersistence.load()?.preferredLanguage ?? "")
      ?? .systemDefault)
  // 言語変更の通知（AppDelegate がメインメニューの再構築へ配線する）。
  var onLanguageChanged: (() -> Void)?
  // 保存系（WindowController+Persistence）が別ファイルから触るため internal。
  let saveDelay = MainActor.assumeIsolated { EditorDelay() }
  // 設定パレットのドメインA連続変更（font-size ←→ 長押し等）の reloadConfig 畳み込み（WindowController+Palette）。
  var pendingConfigReload: DispatchWorkItem?
  // 記憶するウィンドウサイズ（ユーザーが選んだ意図サイズ。表示用クランプは含めない）。
  // 保存はこの値を書き、現フレームは書かない——小画面で起動した際のクランプ縮小値が
  // 記憶を上書きして大画面用サイズを消すのを防ぐ。
  var rememberedWindowSize: WindowSize?
  // 復元時の programmatic な setFrame を windowDidResize の取り込みから除外するフラグ。
  var isApplyingRestoredSize = false
  /// エディターで見せているタブ。無ければエディターは閉じている。あるなら前面の workspace で選んでいるタブ（揃えるのは
  /// `renderSelection` の冒頭）。書き手は選ぶ命令・エディターで見せる命令・⌘E だけで、保存しない。ブラウザが閉じている
  /// （めくり対象がエディター側の）間だけ、替われば ⌥ だけの長押しを打ち切る。
  var editorShownTab: TerminalTab? {
    didSet {
      if editorShownTab !== oldValue, browserMode == .closed {
        optionHold.interrupt()
      }
    }
  }
  /// ⌥ だけの長押しの判定。成立しているかは入力の事実としてここだけが持つ（窓は複製しない）。
  let optionHold: OptionHoldMonitor
  // chrome 更新の coalesce 状態。高頻度 report でも runloop tick 単位に 1 回へ間引く。
  private var chromeDirty = false
  private var chromeFlushScheduled = false
  var lastEmittedTitles: [Int: String] = [:]
  private(set) var sessionTitleTracker: AgentSessionTitleTracker?
  // 設定の in-memory SSOT（global 層）。パレット・control・opacity 系・AgentLauncher の default 解決が読む。
  let settingsStore = SettingsStore()
  // タスク一覧の唯一の正。制御 API と画面が同じ変異メソッドを呼び、変異ごとに tasks.json へ即時保存される。
  // workspace の参照は表示・応答のときに解くので、workspace の復元との順序の依存は無い。
  let taskStore = TaskStore()
  // 自動化の走らせ役。定義の変異はここを通して番人の登録を合わせ、読みと提案のさばきは `automationStore` が持つ。
  // 保持の値は Home の実効設定から読む（自動化は workspace に属さない。通知の設定と同じ読み方）。
  private(set) lazy var automationRunner = AutomationRunner(
    store: AutomationStore(
      opening: AutomationPersistence.open(retention: { [weak self] in
        self?.automationRetention ?? .standard
      })),
    workspaces: { [store] in AutomationWorkspaces(store) },
    recorded: { [weak self] in self?.notifyAutomationRecorded($0.end.automationId, $0.end.nodeId) },
    defined: { [weak self] in self?.automationDefined($0, removed: $1) },
    deleted: { [weak self] in self?.automationDeleted($0, nodeIds: $1) })
  var automationStore: AutomationStore { automationRunner.store }
  // 自動化の試走の係（自動化ごとに 1 つ、メモリだけ）。
  private(set) lazy var automationTrials = AutomationTrials(runner: automationRunner)
  // worktree ごとに動いている agent の索引。flushChrome が作り直し、タスク画面が読む。
  let worktreeAgents = WorktreeAgentActivity()
  let agentSessionTabs = AgentSessionTabs()
  private lazy var waitConditions = WaitConditionWatcher(store: taskStore) { [weak self] in
    self?.notifyWaitResolved(task: $0, $1)
  }
  // 秘書の係。
  private(set) lazy var secretary = Secretary(host: self, localization: localization)
  // パレット提示の拡張（WindowController+Palette）が設定パレットの defaultAgent 配線で触るため internal。
  let agentLauncher = AgentLauncher()
  // アップデート面。状態（UI 唯一の情報源）は updaterService が生成・所有し、提示配線は WindowController+Update。
  let updaterService = UpdaterService()
  // Attention 一覧の単一情報源。flushChrome が snapshot を流し込み、パレットとメニューバーが読む。
  let attentionStore = AttentionStore()
  // 通知音の再生層。見ていないタブの状態変化（WindowController+Sound）と設定パレットの試聴が使う。
  let soundPlayer: AgentSoundPlaying = AgentSoundOutput.make()
  // 通知センター。通知先が通知センターの自動化の知らせが使う。押された通知を受ける delegate は
  // applicationDidFinishLaunching を抜ける前に据わっている要があり、窓はその中で作られるので init で作る。
  let systemNotifier: SystemNotifying = SystemNotifierOutput.make()
  // エージェントセッションの寿命ログ（agent-sessions.jsonl）の書き手。起動時に読んで剪定した結果を
  // メモリに持ち、タブの同一性の遷移（wire の onIdentityTransition）を積む。復元（restore）より先に
  // 出来ていることが要る——復元タブの起床が opened を書く。
  let sessionLog = AgentSessionLog()
  // 連のエディターが文書を開くときの面の作り方。打ち切った行の印の文言は、面を作る時点の UI の言語で決まる。
  private(set) lazy var editorSurfaces = EditorSurfaces(
    queriesRoot: BundledResources.root,
    language: { [weak self] in self?.localization.language ?? .systemDefault })
  // ボードの状態と器（どちらも 1 つだけ）。前面の workspace がボードを持つ間、器が content に載り、そのボードを映す。
  private(set) lazy var board: BoardModel = {
    let automation = BoardAutomationModel(runner: automationRunner)
    automation.onAsk = { [weak self] ask in
      guard let self else { return .claudeMissing }
      do throws(Secretary.Refusal) {
        try self.secretary.ask(ask, from: .board)
        return nil
      } catch {
        return error
      }
    }
    return BoardModel(automation: automation, widgets: [])
  }()
  private(set) lazy var boardView: BoardView = {
    let view = BoardView(
      model: board, translucency: chromeTranslucency, localization: localization,
      fontResolver: fontResolver)
    view.onWindowCommand = { [weak self] command in self?.handleWindowCommand(command) }
    return view
  }()

  // 読みは store へ転送する（制御チャネル・chrome・パレット・永続・テストが多数の箇所で読むため、
  // 従来の可視性（internal）を保って読み site を無改変にする）。所有と全ミューテーションは store。
  var workspaces: [Workspace] { store.workspaces }
  var activeWorkspace: Int { store.activeWorkspace }
  var current: Workspace { store.current }
  /// 前面 overlay の種別（テスト用の検査面）。
  var presentedOverlay: AppShellModel.Overlay { model.overlay }

  /// `window` は、この controller が中身を載せるウィンドウ。省けば標準の形の `OrbeWindow` を作る。
  init(window: OrbeWindow = OrbeWindow()) {
    self.window = window
    let statusModel = StatusRowModel()
    self.statusModel = statusModel
    browserSession = Self.makeBrowserSession(language: localization.language)
    browserView = BrowserLayerView(
      session: browserSession, localization: localization, fontResolver: fontResolver)
    let model = AppShellModel(statusModel: statusModel, content: NSView(), browser: browserView)
    self.model = model
    hostingView = ChromeHostingView(
      rootView: AppShell(
        model: model, translucency: chromeTranslucency, agentIconResolver: agentIconResolver,
        fontResolver: fontResolver, localization: localization))
    store = SessionStore()  // 実体の populate は super.init 後（wire に self が要る）
    optionHold = OptionHoldMonitor(window: window)
    super.init()
    sessionTitleTracker = makeSessionTitleTracker()
    wireOptionHold()
    wireBrowser()

    // タイトルバーは表示しない。chrome（StatusRow）がその領域を占め、
    // 信号機ボタンだけがコンテンツ上に残る。
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isRestorable = false  // OS 標準復元を無効化し、自前 JSON 復元に一本化
    window.delegate = self
    window.contentView = hostingView
    syncWindowOpacity()  // 起動時に既定 95% の背景透過を適用（WindowController+Opacity）
    // 背景ブラーの初回適用は windowDidBecomeKey が担う（init は windowNumber 未確定で CGS が効かない）。
    // SwiftUI に content スロット（端末の器）を即マウントさせ、初回の描画（`renderSelection`）の
    // makeFirstResponder が成立する（= 起動直後からアクティブタブがキー入力を受ける）状態を作る。
    hostingView.layoutSubtreeIfNeeded()
    wireChromeCallbacks()
    systemNotifier.onOpenAutomation = { [weak self] in
      self?.openAutomationFromSystemNotification($0)
    }

    // 言語が決まっていれば、復元が Home のタブを起こすより前にフォルダを用意する
    // （無いままだと、そのタブだけ Orbe の操作の指示が無いまま起きる）。初回は言語選択の確定を待つ（showFirstRunFlow）。
    if AppStatePersistence.load()?.preferredLanguage != nil { prepareHomeFolder() }
    if let file = WorkspacePersistence.load() {
      restore(from: file)  // activateCurrent 経由で applyActiveWorkspaceConfig（外観＋gui.conf）が走る
    } else {
      let home = FileManager.default.homeDirectoryForCurrentUser.path
      store.load(workspaces: [Workspace(name: "default", rootPath: home)], activeWorkspace: 0)
      newTab()
      // 初回起動（復元なし）も実効設定の反映集約点を通す。gui.conf の theme 定数行が初回から
      // 無いと、ユーザー ~/.config/ghostty の theme 指定が初回起動に限り勝ってしまう。
      applyActiveWorkspaceConfig()
    }
    ensureHome()  // 復元・新規のどちらの後にも 1 回（先に置くと復元の配列で上書きされる）
    startBrowserSession()
    agentLauncher.appModel = model
    agentLauncher.localization = localization  // 起動パレット・オンボーディングの文言引き用
    configureAgentDefaults()
    // 起動パレット・Cmd+Shift+C の起動。アクティブ workspace の新タブで解決済みエージェント（絶対パスまたはカスタム起動コマンド）を起こす。
    agentLauncher.onLaunch = { [weak self] agent, env in self?.launchAgent(agent, env: env) }
    // 起動/オンボーディング overlay の畳み込みも、他 overlay と同じく teardown 後の次 tick で focus を再確定する。
    agentLauncher.onDismissPalette = { [weak self] in
      self?.focusSelection()
      self?.reconfirmFocusNextTick()
    }
    // 同梱プラグインの実体化はオンボーディングとも言語選択とも独立に、どちらのゲートにも入れず
    // 毎起動無条件に走らせる（実体化した安定パスはオンボーディングの導入もそのまま使う）。
    agentLauncher.syncAgentPluginOnLaunch()
    showFirstRunFlow()  // 初回言語選択（preferredLanguage 未設定時）→ 既存 Onboarding（各 CLI へ導入）
    cleanupLegacyCompletionIfNeeded()  // 旧方式が zshrc へ書いた managed block を一度だけ除去
    wireUpdateUI()  // アップデート提示導線を配線し、ゲートを通れば update サイクル開始
    automationRunner.start()  // 全ノードを番人へ載せる（過ぎていた間隔の回はここで 1 回だけ走る）
    waitConditions.start()
    window.center()
  }

  deinit {
    sessionTitleTracker?.stop()
    stopBrowserSession()
  }

  /// chrome（StatusRow・SwiftUI ルート）からの操作コールバック配線。
  private func wireChromeCallbacks() {
    statusModel.onSelect = { [weak self] i in self?.select(i) }
    statusModel.onSelectBoard = { [weak self] in self?.select(.board) }
    // 中クリック＝タブごと閉じる。切替を挟まず唯一の閉鎖集約点へ渡す（範囲外 index は onSelect 同様に無視）。
    statusModel.onCloseTab = { [weak self] i in
      guard let self, self.current.tabs.indices.contains(i) else { return }
      self.closeTab(self.current.tabs[i], origin: .gesture)
    }
    // コンテキストメニューは開いたまま時間が経ちうるので、位置 index でなく id で解決する。
    statusModel.onResetAgentState = { [weak self] id in
      guard let self, let tab = self.current.tabs.first(where: { $0.id == id }) else { return }
      tab.resetAgentState()
      self.refreshChrome()  // タブグリフ・横断ストリップ・Attention 一覧を再投影
    }
    statusModel.onOpenTabAddMenu = { [weak self] in self?.showTabAddMenu() }
    statusModel.onOpenWorktreePalette = { [weak self] in self?.showWorktreePalette() }
    statusModel.onAttentionTap = { [weak self] in self?.showAttentionPalette() }
    // タブ非依存 chrome コマンドの window レベル配信（surface が居ない0タブでも届く）。
    hostingView.onWindowCommand = { [weak self] command in
      self?.handleWindowKeyCommand(command) ?? false
    }
    statusModel.onReorder = { [weak self] from, to in
      guard let self, self.store.moveTab(from: from, to: to) else { return }
      self.tabsDidReorder()
    }
    statusModel.onReorderSegment = { [weak self] from, to in
      guard let self, self.store.moveSegment(containing: from, to: to) else { return }
      self.tabsDidReorder()
    }
    model.onOverlayChange = { [weak self] in self?.overlayDidChange() }
  }

  /// ⌥ だけの長押しの判定へ、成立の条件と成立・終わりの知らせ先を配線する。
  private func wireOptionHold() {
    optionHold.windowAllows = { [weak self] in self?.allowsPeek ?? false }
    optionHold.onChange = { [weak self] in self?.optionHoldDidChange() }
  }

  /// アクティブ workspace のタブ順が変わった（並び替え・cd 再判定）。順が変わると editingIndex
  /// （位置 index）が別タブを指す（count 不変で StatusRowView 側の onChange も検知不能）ので編集中なら
  /// 畳み、current.tabs 順を再投影して新順を workspaces.json へ（1 秒デバウンス）。
  private func tabsDidReorder() {
    if statusModel.editingIndex != nil { endTabRename() }
    refreshChrome()
    scheduleSave()
  }

  // MARK: - タブ（アクティブ workspace 内）

  /// タブ（TerminalTab）に上位への通知クロージャを配線する。生成は呼び出し側。
  /// 制御チャネル（WindowController+Control）も使うため internal。
  func wire(_ tab: TerminalTab, in ws: Workspace) -> TerminalTab {
    lastEmittedTitles[tab.id] = tab.displayTitle(workspaceRoot: ws.rootPath)
    tab.onClose = { [weak self, weak tab] origin in self?.closeTab(tab, origin: origin) }
    tab.onTitleChange = { [weak self, weak tab, weak ws] in self?.tabDidChangeTitle(tab, in: ws) }
    tab.onPwdChange = { [weak self, weak tab, weak ws] in self?.tabDidReportPwd(tab, in: ws) }
    tab.onAgentStateChange = { [weak self] in
      self?.consumeVisibleTabDone()
      self?.refreshChrome()
    }
    tab.onIdentityTransition = { [weak self, weak tab] transition in
      guard let self, let tab else { return }
      self.recordSessionEvent(transition, of: tab)
    }
    tab.onWindowCommand = { [weak self] command in self?.handleWindowCommand(command) }
    return tab
  }

  /// 今の workspace に shell のタブを開く（場所は選んでいるタブの cwd、無ければ workspace の root）。
  /// 初回起動・⌘T・タブ追加メニューの `shell` の行が呼ぶ。
  func newTab() {
    openTab(workspaceIndex: activeWorkspace, cwd: nil)
  }

  /// アクティブ workspace の選んでいるタブ。ボード・空なら nil（ボードには場所も面も無いので、0 タブと同じ扱い）。
  var activeTab: TerminalTab? { current.selectedTab }

  /// chrome 更新を要求する。`window.title`（Mission Control 用・O(1)）は即時反映し、重い StatusRow
  /// snapshot（全 workspace×全タブ走査）は dirty を立て runloop tick 末尾に 1 回だけ予約。
  /// 同一 turn 内の N 回の要求（高頻度 report_agent 等）は 1 回の `flushChrome` に畳む。
  func refreshChrome() {
    window.title = current.name
    chromeDirty = true
    guard !chromeFlushScheduled else { return }
    chromeFlushScheduled = true
    DispatchQueue.main.async { [weak self] in self?.flushChrome() }
  }

  /// coalesce した StatusRow 更新を現アクティブ workspace の**最新**状態へ実反映する
  /// （取りこぼしゼロ＝中間状態のみ落ち最終状態は必ず反映）。同期反映が要る経路（テスト）は直接呼ぶ。
  func flushChrome() {
    chromeFlushScheduled = false
    guard chromeDirty else { return }
    chromeDirty = false
    statusModel.update(
      StatusRowModel.Snapshot(
        workspace: current.name,
        strip: tabStrip(of: current),
        selection: chromeSelection(of: current),
        boardLabel: store.hasBoard(current) ? current.name : nil,
        location: chromeLocation,
        rollup: AgentRollup.ordered(AgentRollup.grandTotal(of: workspaces))))
    refreshAttentionSnapshot()  // Attention 一覧も同じ coalesce 契機で追従（WindowController+Attention）
    refreshClosedAgentsPalette()  // ⇧⌘T の一覧も同じ契機で追従（WindowController+ClosedAgents）
    refreshWorkspacePaletteLiveStates()  // 表示中の workspace パレットの行チップも同じ契機で追従
    refreshWorktreeAgents()  // タスク画面の agent の札も同じ契機で追従
    refreshAgentSessionTabs()  // タスク画面の会話の行と解けた待ちの ⌘↵ も同じ契機で追従
    syncSessionTitles()
    syncBrowserLiveTargets()
  }

  /// OSC 7 の cwd 報告を受けた。根が変わっていれば連を付け替え（`moveToGroup`）、隣接不変条件が破れていれば
  /// タブを移し（アクティブ workspace の順が変わったときだけ打ちかけの改名を畳む）、content を照合し、行の cwd 表示を
  /// 更新し、永続保存を予約する。
  private func tabDidReportPwd(_ tab: TerminalTab?, in workspace: Workspace?) {
    guard let tab else { return }
    if let workspace { emitDisplayTitleIfNeeded(for: tab, in: workspace) }
    let key = GitWorktreeRoot.root(of: tab.cwd)
    guard key != tab.groupKey else {
      refreshChrome()
      scheduleSave()
      return
    }
    let old = tab.group
    moveToGroup(tab, key: key)
    let reordered = store.regroup(tab) == activeWorkspace
    reconcileContent()
    if tab.group !== old, tab === activeTab, model.overlay == .none { focusSelection() }
    if reordered {
      tabsDidReorder()
    } else {
      refreshChrome()
      scheduleSave()
    }
  }

  // アプリ前面復帰：背面で届いていた、見ているタブ（`visibleTab`）の done を消費する。
  func windowDidBecomeKey(_ notification: Notification) {
    consumeVisibleTabDone()
    refreshChrome()
    syncWindowBlur()  // 可視後の初回適用（起動時 init は windowNumber 未確定で CGS ブラーが効かない）
    browserWindowDidBecomeKey()
  }

  func windowDidResignKey(_ notification: Notification) {
    optionHold.cancel()
    browserWindowDidResignKey()
  }

  // chrome の前面／退いた姿は key でなく main で決める（Orbe のメニューやダイアログが key の間も窓は前面）。
  func windowDidBecomeMain(_ notification: Notification) {
    model.windowIsMain = window.isMainWindow
  }

  func windowDidResignMain(_ notification: Notification) {
    model.windowIsMain = window.isMainWindow
  }
}

extension AutomationWorkspaces {
  /// 今の workspace の値。
  init(_ session: SessionStore) {
    self.init(
      all: session.workspaces.map {
        AutomationWorkspace(id: $0.id, name: $0.name, root: $0.rootPath)
      }, home: session.homeIndex.map { session.workspaces[$0].id })
  }
}
