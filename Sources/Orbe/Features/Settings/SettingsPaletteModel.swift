import OrbeSound
import SwiftUI

/// Cmd+, で開く設定パレットの状態機械（ドリルイン式）。
///
/// - root（絞り込み入力欄あり）: 先頭に「スコープ」行（グローバル ⇄ この workspace）、続いてレジストリの設定行を
///   現在値つきで出す。↑↓ で行選択、スコープ行は ←/→/↵ で反転、stepper 行は ←→ で増減、toggle 行は
///   ←/→/↵ で反転、drillIn 行は ↵/→ で潜る、Esc で閉じる。workspace スコープでは行を ⌫ で上書き解除
///   （global 継承へ戻す）——絞り込み欄フォーカス中はクエリ空のときだけ ⌫ が継承解除・非空なら文字削除。
/// - font/tabTitleFont/emojiFont/theme/agent/agentStates/agentIcon/notificationSound: サブパレット
///   （`SettingsPaletteModel+Subpalette`）。通知音だけは行の移動がその場の試聴を伴う
///   （`SettingsPaletteModel+Sound`）。
///
/// 全設定は同じ `onApply`（単一代入 `SettingChange`＋スコープ）で global（settings.json）か workspace 上書きへ
/// 反映し、生成 conf 再生成・ライブ反映は提示元（WindowController）が担う（defaultAgent も同経路）。
/// 値の解決と表示は `ScopedSettingsValues` に閉じる。
@Observable final class SettingsPaletteModel {
  /// 設定変更を適用する。単一代入とスコープを渡し、対象への保存・生成 conf 再生成・ライブ反映は提示元が行う。
  var onApply: (SettingChange, SettingsScope) -> Void = { _, _ in }
  var onDismiss: () -> Void = {}
  /// UI 言語の選択を提示元へ通知する（descriptor 非経由の特別行＝レジストリの SettingChange と別経路）。
  /// 提示元が「ストア更新 → メインメニュー再構築 → preferredLanguage 永続化」を束ねる。
  var onSelectLanguage: (Language) -> Void = { _ in }
  /// グローバル ⌘⌘ 権限行の ↵/→ で System Settings（Accessibility）を開く（提示元が配線）。
  var onOpenAccessibilitySettings: () -> Void = {}
  /// 通知音の試聴（nil＝鳴らさず止めるだけ＝「なし」行）。提示元が再生層へ繋ぐ。
  /// 叩くのは通知音サブパレットの行移動と root の音量行で、**設定を書くかは経路ごとに違う**——
  /// サブパレットは聴くことと決めることを分けて書かず（書くのは ↵ の確定だけ）、音量行は書いた
  /// 新しい値で鳴らす（音量は数字でなく耳で決めるため）。
  /// 音量まで渡すのは、耳に届く値が root 行の表示と食い違わないため——値の解決はこのスコープの
  /// 実効値（`ScopedSettingsValues`）だけが持つ規約で、提示元は別の解決を持ち込まない。
  var onPreviewSound: ((ResolvedSource?, AgentSoundEvent, Int) -> Void)?
  /// 音声ファイルを選ばせる（本物は NSOpenPanel。nil＝キャンセル or 未配線）。提示元が配線する
  /// ——テストが実ダイアログを開かないための seam で、`onPreviewSound` と同じ流儀。
  var pickSoundFile: (() -> URL?)?
  /// 選んだファイルをその場で取り込む（デコード→打ち切り→正規化→保存）。本物は `SoundFileImporter`。
  var importSoundFile: ((URL) -> Result<CustomSoundSource, SoundFileImporter.ImportError>)?

  /// 現在の UI 言語ホルダー。言語行のマーカー・root 行の現在値表示・自身の文言（breadcrumb/hint）が読む。
  let localization: LocalizationStore

  // ドリル遷移（drillIn/returnTo*）を `SettingsPaletteModel+Navigation` へ分離するため internal。
  enum Mode {
    case root, font, tabTitleFont, emojiFont, theme, agent, harnessDefaultAgent,
      harnessDefaultModels, harnessDefaultModel(HarnessAgentKind),
      harnessApprovalPolicy,
      agentLaunchCommands, agentStates, agentIcon(AgentStateIcon.Kind), worktreeDirPresets,
      worktreeDirCustom, language, update, notificationSound, notificationSoundCustom, subpalette
  }

  /// root 行。先頭のスコープ切替行と、セクション見出し・設定行・特別行・ハーネス委譲行。
  /// キー操作は行 index でなくこの kind で分岐する（見出し差し込みで index がズレないため）。
  enum RootRow {
    case scope
    case sectionHeader(RootSection)
    case setting(SettingDescriptor)
    case agentLaunchCommands  // デフォルトエージェント直下の集約行（3 エージェントを起動コマンド編集画面へ）。
    case harnessDefaultModels  // ハーネスの既定 CLI 直下の集約行（3 CLI の既定モデル設定へ）。
    case subpalette(SettingsSubpaletteEntry)
    case language  // レジストリ非経由の特別行（UI 言語のドリルイン）。
    case update  // レジストリ非経由の特別行（アップデートのドリルイン）。
    case cmdTapPermission  // グローバル ⌘⌘（メニューバー）の権限状態行。設定値ではない（読み取り表示のみ）。
  }

  let rootOrder = SettingsRegistry.rootOrder
  /// 絞り込み後に実際に表示している root 行（選択 index → 行の対応）。クエリ空なら `rootRows` 全行。
  var visibleRootRows: [RootRow] = []

  let render = PaletteModel()
  /// 現在の面。遷移は `setMode` だけが行い、キー意図の分岐（`+Keys`）と行組み立てが読む。
  private(set) var mode: Mode = .root
  /// 潜る前にいた root 行の識別子（復帰時に全行 `rootRows` から位置を引き直す）。
  var rootRowBeforeDrill: RootRowIdentity = .setting(.fontSize)
  /// 状態一覧からアイコン候補へ潜る前にいた状態行の index（agentIcon から agentStates へ戻る復元用）。
  var stateRowBeforeDrill = 0

  /// 開封時点に紐づく workspace の ID。削除時の設定パレット清算判定に使う。
  let workspaceId: UUID

  /// パレット 1 開封ごとのハーネス可変セッション（非同期件数集計と入口配列を専有）。
  @ObservationIgnored let harnessSession: HarnessSettingsSession?
  /// テスト・プレビュー用の統合モデルカタログ注入 seam（未指定時は `harnessSession?.context.modelCatalog`）。
  @ObservationIgnored let harnessModelCatalogProvider:
    ((EffectiveSettings) -> HarnessModelCatalogSnapshot)?
  /// 既定モデル 2 段ドリル入場時に 1 回だけ取得して保持する統合モデルカタログ（未配線時は nil）。
  @ObservationIgnored var harnessModelCatalogSnapshot: HarnessModelCatalogSnapshot?
  /// 既定モデル 2 段目の表示行種別（選択 index → 行種別の対応）。
  var harnessDefaultModelPickerRows: [HarnessModelPickerRows.RowKind] = []
  /// ルートのハーネスセクションへ登録する委譲サブパレット入口。
  let harnessEntries: [SettingsSubpaletteEntry]
  /// 現在開いている委譲サブパレットのコントローラ（単一スロット）。
  @ObservationIgnored var activeSubpalette: (any SettingsSubpaletteController)?
  /// 委譲サブパレットへ渡す親操作ホスト（`owner` 弱参照のため循環しない）。
  @ObservationIgnored lazy var subpaletteHost: SettingsSubpaletteHost = MainActor.assumeIsolated {
    SettingsSubpaletteHost(owner: self, localization: localization)
  }

  // 以下は行組み立て（`SettingsPaletteModel+Subpalette.swift`）と共有するため internal。

  /// 現在値の行 index（サブモードの表示行に対する。root と、現在値が表示行に無いときは nil）。
  var currentRowIndex: Int?

  /// 通知音サブパレットの試聴対象（完了 / 入力待ち）。⇥ とセグメントのクリックで反転する**面の状態**で、
  /// 設定には書かない。入場のたび `.done` へ戻す（前回を持ち越すと、開いた瞬間に何が鳴るか予測できない）。
  var previewEvent: AgentSoundEvent = .done

  // 試聴インジケータ（EQ）の状態。格納プロパティなのでここに置き、読み書きは `+Sound` だけが行う
  // （extension には格納プロパティを置けない）。

  /// EQ を出す行の**同一性**。行 index で持たない——理由行（notice）の出入りや絞り込みで行が
  /// 組み直されると、同じ index が別の行を指してしまい、鳴っている音と無関係な行が光る。
  /// 「どの行か」を意味で持ち、現在の行集合に対して**引き直す**（`previewRow(for:)`）。
  enum PreviewTarget: Equatable {
    /// root の設定行（音量行）。絞り込みで index が動くので SettingID で指す。
    case rootSetting(SettingID)
    /// 通知音サブの行。この面の行集合は固定（なし＋12 案＋カスタム）なので index がそのまま同一性。
    case notificationSound(row: Int)
    /// カスタム設定サブの行。notice の増減で index が動くので行の種別で指す。
    case soundCustom(SoundCustomRow)
  }

  /// 試聴インジケータ（EQ）の点灯状態。**どの行で**・**何の音を**鳴らしたかを 1 つで持つ
  /// ——EQ の色は「今どの面にいるか」でなく「何を鳴らしたか」で決まるため。
  struct PreviewIndicator {
    var target: PreviewTarget
    var event: AgentSoundEvent
  }

  /// 試聴中の行と対象（EQ を出す行）。鳴り終わり（音の長さ）で自動的に nil へ戻る**面の状態**で、
  /// 設定にも `PaletteModel.rows` にも書かない。
  var previewIndicator: PreviewIndicator?
  /// 先行する消灯予約を無効化する世代（↑↓ 連打で消灯が食い違わない）。
  var previewGeneration = 0
  /// 鳴り終わりの予約。既定は main queue。テストは手動スケジューラへ差し替えて 2 秒待たずに消灯を見る
  /// （`onApply` / `onPreviewSound` と同じ「提示元が埋める口」の流儀）。
  var schedulePreviewEnd: (TimeInterval, @escaping () -> Void) -> Void = { delay, fire in
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: fire)
  }

  /// worktreeDir 入力の直前の不正確定理由（語彙の説明行の先頭に差し込んで出す）。
  /// 編集（queryChanged）と入場（drillIn）でクリアし、エラーは確定時にだけ評価する。
  var worktreeDirError: String?

  /// カスタム音源の取り込みに失敗した理由（カスタム設定サブの先頭に 1 行差し込んで出す）。
  /// 入場と、この面での次の操作（取り込みのやり直し・トグル・戻り）でクリアする——行の移動では
  /// 消さない（読みたい理由が、読もうと動いた瞬間に消えないため）。
  var customSoundError: String?

  /// エージェント起動コマンド編集画面の状態。入場時に構築し、離脱（Esc）で破棄する。
  var agentLaunchCommandEditor: AgentLaunchCommandEditorModel?

  /// 設定値の解決モデル（global 層・workspace 上書き層・現在スコープ・表示の語彙）。
  var values: ScopedSettingsValues
  /// アップデートの状態モデル（nil＝アップデート面なし。テスト・provider 無し環境では行ごと出さない）。
  let update: UpdateState?
  let fontNames: [String]
  /// 全 family（等幅制限なし）。タブタイトルフォントサブパレットの列挙が使う。
  let allFontNames: [String]
  /// PATH で検出されたエージェント一覧（起動パレットと同じ検出結果）。
  var detectedAgents: [String]
  /// 初回の外部 CLI 検出を一度でも完了したか。
  var hasResolvedCatalog: Bool
  /// グローバル ⌘⌘（背面 global monitor）の権限判定。nil＝行を出さない（テスト・gallery の既定）。
  /// 開くたびに評価する（System Settings で付与して戻った直後の再表示に追従）。
  let cmdTapPermissionGranted: (() -> Bool)?
  /// theme サブパレットの固定3択（Auto / Dark / Light 順）。選択 index → ThemeMode の対応。
  static let themeModes: [ThemeMode] = [.auto, .dark, .light]
  /// emoji フォントサブパレットの固定2択（既定 Noto を先頭）。選択 index → EmojiFontMode の対応。
  static let emojiFontModes: [EmojiFontMode] = [.noto, .apple]
  // filter 型フォントサブ（font / tabTitleFont・モード排他）で現在表示中の名前（選択 index → 名前の対応）
  // と、先頭に解除行を出しているか（クエリ空のときだけ）。
  var fontRows: [String] = []
  var fontDefaultRowVisible = false

  /// 編集中スコープの GUI 起動候補・既定・初回検出待ち（全 GUI 入口の単一真実源）。
  var guiAgentState: AgentLaunchResolution {
    AgentLauncher.resolveGUIState(
      detected: detectedAgents.map { AgentCLI(command: $0, path: $0) },
      settings: values.effective,
      hasResolvedCatalog: hasResolvedCatalog
    )
  }

  /// 編集中スコープで利用可能なエージェント一覧（PATH 検出 ∪ 実効カスタム起動コマンド＋末尾 `harness`）。
  /// 同じパレット内で起動コマンドを設定・解除した直後に `デフォルトエージェント` 候補へ反映される。
  var agents: [String] {
    guiAgentState.options.map(\.command)
  }

  /// 実際に起動される default agent。初回 CLI 検出待ちの過渡状態では nil を返し、
  /// root 表示・サブの ●・初期ハイライトがこの 1 つを読む。
  var resolvedAgent: String? {
    guiAgentState.defaultCommand
  }

  init(
    values: ScopedSettingsValues, fontNames: [String], allFontNames: [String] = [],
    agents: [String], localization: LocalizationStore, update: UpdateState? = nil,
    cmdTapPermissionGranted: (() -> Bool)? = nil, hasResolvedCatalog: Bool = true,
    harnessContext: HarnessSettingsContext? = nil,
    harnessEntries: [SettingsSubpaletteEntry]? = nil,
    harnessModelCatalog: ((EffectiveSettings) -> HarnessModelCatalogSnapshot)? = nil,
    workspaceId: UUID? = nil
  ) {
    self.workspaceId = workspaceId ?? harnessContext?.workspaceId ?? UUID()
    self.values = values
    self.update = update
    self.fontNames = fontNames
    self.allFontNames = allFontNames
    self.detectedAgents = agents
    self.hasResolvedCatalog = hasResolvedCatalog
    self.localization = localization
    self.cmdTapPermissionGranted = cmdTapPermissionGranted
    let session = harnessContext.map { ctx in MainActor.assumeIsolated { ctx.makeSession() } }
    self.harnessSession = session
    self.harnessModelCatalogProvider = harnessModelCatalog
    self.harnessEntries =
      harnessEntries ?? session.map { s in MainActor.assumeIsolated { s.entries } } ?? []
    render.onScrimTap = { [weak self] in self?.dismissFromSubpalette() }
    render.onTapRow = { [weak self] i in
      guard let self, self.render.rows.indices.contains(i), self.render.rows[i].enabled else {
        return
      }
      self.render.selected = i
      self.activate()
    }
    render.onUp = { [weak self] in self?.render.move(-1) }
    render.onDown = { [weak self] in self?.render.move(1) }
    render.onJumpTop = { [weak self] in self?.render.jump(-1) }
    render.onJumpBottom = { [weak self] in self?.render.jump(1) }
    render.onActivate = { [weak self] in self?.activate() }
    render.onLeft = { [weak self] in self?.leftArrow() }
    render.onRight = { [weak self] in self?.rightArrow() ?? false }
    render.onEscape = { [weak self] in self?.escape() }
    render.onDelete = { [weak self] in self?.deleteKey() }
    render.onQueryChange = { [weak self] in self?.queryChanged() }
    render.onSelectionChanged = { [weak self] _ in self?.previewSelectedRow() }
    render.onTab = { [weak self] in self?.handleTab(forward: true) ?? false }
    render.onBacktab = { [weak self] in self?.handleTab(forward: false) ?? false }
    render.onTapSegment = { [weak self] i in self?.tapSegment(i) }
    bindHarnessCatalogSummary()
    rebuild()
    render.place(rootRowIndex(for: .setting(.fontSize)) ?? 0)
    render.clampSelection()
  }

  /// 通知音サブパレットにいるか（試聴の分離ファイルが `mode` を直に見ないための問い）。
  var isNotificationSoundMode: Bool {
    if case .notificationSound = mode { return true }
    return false
  }

  /// セグメントクリックのモード別ディスパッチ（通知音は試聴対象切替・起動コマンドはエージェント切替）。
  private func tapSegment(_ index: Int) {
    switch mode {
    case .notificationSound:
      selectPreviewEvent(index)
    case .agentLaunchCommands:
      guard let editor = agentLaunchCommandEditor, AgentCatalog.supported.indices.contains(index)
      else { return }
      editor.selectTab(AgentCatalog.supported[index])
    case .subpalette:
      tapSubpaletteSegment(index)
    default:
      break
    }
  }

  /// first responder を現在のモードへ移す（focusToken を進め、SwiftUI が描画後に focus を確定する）。
  func focus() { render.focus() }

  /// 単一代入を values へ反映し、提示元へ通知する（面ごとの確定処理も必ずこの漏斗を通す）。
  func assign(_ change: SettingChange) { assign(change, scope: values.scope) }

  // MARK: - モード遷移・描画

  /// mode を切り替えて行を組み直し、選択を決める（ドリル遷移は `SettingsPaletteModel+Navigation`）。
  /// `prefill` は入力欄を持つモードの初期クエリ。行の組み立てが query を読むモードがあるため、
  /// 空へ戻すのでなくここで確定させてから `rebuild()` に渡す。
  func setMode(_ m: Mode, select: Int? = nil, prefill: String = "") {
    if case .subpalette = mode {
      if case .subpalette = m {
      } else {
        leaveActiveSubpalette()
      }
    }
    switch m {
    case .harnessDefaultModels, .harnessDefaultModel:
      break
    default:
      harnessModelCatalogSnapshot = nil
      harnessDefaultModelPickerRows = []
    }
    render.clearScrollEdgeRequest()
    // 通知音の面へ入るたび試聴対象を「完了」へ戻す（前回の対象を持ち越さない）。
    if case .notificationSound = m { previewEvent = .done }
    cancelPreviewIndicator()  // 面を移るときは EQ を必ず畳む（予約中の消灯も無効化する）
    mode = m
    render.query = prefill
    rebuild()  // ここで currentRowIndex が確定する
    render.place(select ?? currentRowIndex ?? 0)  // 面の組み立てによる配置＝入場では鳴らさない
    render.clampSelection()
    focus()  // 入力欄なしモードは CardKeyCapture、入力欄ありモードは TextField が focusToken で focus を取る
  }

  /// 現在の mode の行を組み直す（mode はそのまま。入力途中の再描画に使う）。
  func rebuild() {
    // 面ごとの装飾は組み直すたび白紙から（立てるのは各 rebuild だけ）。
    currentRowIndex = nil
    render.segments = []
    render.caption = ""
    render.customBody = nil
    render.customBodyFocusesCard = false
    render.headerPills = []
    switch mode {
    case .root: rebuildRoot()
    case .font: rebuildFont()
    case .tabTitleFont: rebuildTabTitleFont()
    case .emojiFont: rebuildEmojiFont()
    case .theme: rebuildTheme()
    case .agent: rebuildAgent()
    case .harnessDefaultAgent: rebuildHarnessDefaultAgent()
    case .harnessDefaultModels: rebuildHarnessDefaultModels()
    case .harnessDefaultModel(let kind): rebuildHarnessDefaultModel(kind: kind)
    case .harnessApprovalPolicy: rebuildHarnessApprovalPolicy()
    case .agentLaunchCommands: rebuildAgentLaunchCommands()
    case .agentStates: rebuildAgentStates()
    case .agentIcon(let kind): rebuildAgentIcon(kind: kind)
    case .worktreeDirPresets: rebuildWorktreeDirPresets()
    case .worktreeDirCustom: rebuildWorktreeDirCustom()
    case .language: rebuildLanguage()
    case .update: rebuildUpdate()
    case .notificationSound: rebuildNotificationSound()
    case .notificationSoundCustom: rebuildNotificationSoundCustom()
    case .subpalette: rebuildSubpalette()
    }
    // 行が入れ替わったので EQ の行を引き直す。点灯そのものは `+Sound` が握るが、**位置は行集合に
    // 従属する**——組み直した後に置き直さないと、notice の出入りで別の行が光る。
    syncPreviewAccessory()
    render.clampSelection()
  }
}
