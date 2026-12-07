import AppKit

/// エージェント起動の一式（検出カタログ・起動パレット・デフォルト設定）を束ねる。
/// WindowController からは「起動依頼をどう叶えるか」だけを受け取り、overlay の提示は注入された
/// `AppShellModel` の overlay 状態を立て下げて行う（「何を起こすか」と「どう見せるか」を分ける）。
final class AgentLauncher {
  /// SwiftUI ルートの overlay 状態（提示先）。WindowController が注入する。
  weak var appModel: AppShellModel?
  /// 現在言語ホルダー（起動パレット・オンボーディングの文言引き）。WindowController が所有ストアを注入する。
  var localization = LocalizationStore(language: .systemDefault)
  /// 新タブでの起動依頼（起動候補と、引き継ぐ追加環境変数）。
  var onLaunch: ((AgentLaunchOption, [String: String]) -> Void)?
  /// パレット/オンボーディングを閉じた通知（フォーカス返却用）。
  var onDismissPalette: (() -> Void)?
  /// アクティブ WS で利用可能な GUI 起動候補を返す provider。WindowController が注入。
  /// 未注入時は生の PATH 検出結果（`.cli(.detected)`）＋末尾 `.harness` へフォールバックする。
  var availableAgentsProvider: (() -> [AgentLaunchOption])?
  /// アクティブ WS の実効 default agent（生値・未設定/未検出もあり得る）を返す provider。WindowController が注入。
  /// 実際に起動される default は resolvedDefaultCommand（利用可能エージェントへ解決）。
  var configuredDefault: (() -> String?)?
  /// 起動パレットの「デフォルトに設定」で実効の default agent を替える窓口。WindowController が注入（書き込み先の層は
  /// WindowController の規則が決める）。
  var onSetDefault: ((String) -> Void)?
  /// オンボーディングで選んだ default agent を global スコープへ書く窓口。WindowController が注入。
  var onSetGlobalDefault: ((String) -> Void)?
  /// 各 CLI へプラグインを登録するか。登録は利用者の CLI の設定（登録先・コピー）を書き換えるので、隔離起動は登録せず、
  /// 登録のためのオンボーディングも出さない。隔離起動のタブの agent は、常用の Orbe が登録したプラグインで動く。
  var registersPlugin = !StateDir.isIsolated

  private let catalog = AgentCatalog()
  private var installProc: Process?  // 導入中の install.sh を寿命つなぎで保持
  // 起動時に実体化できた安定パス（オンボーディングの導入もここを使う）。実体化に失敗すれば nil の
  // ままなので、常に算出できる `AgentPluginInstaller.stablePluginDir`（置き場）とは別物。
  private var materializedPluginDir: URL?

  init() {
    catalog.onChange = { [weak self] in self?.reloadPalette() }
    catalog.onResolved = { [weak self] in self?.handleResolved() }
    catalog.refresh()  // アプリ起動時の 1 回
  }

  /// Cmd+Shift+C。デフォルトエージェントを起動（利用可能なエージェントがゼロならパレットの空状態を見せる）。
  func launchDefault() {
    guard let agent = resolvedDefault() else {
      showPalette()
      return
    }
    launch(agent)
  }

  /// Cmd+Shift+A。エージェント起動パレットを開く（既に開いていれば再フォーカス）。
  /// 開くたびに裏で再検出し、届いたら表示へ反映する（refresh は in-flight ガード付き）。
  func showPalette() {
    catalog.refresh()
    guard let appModel else { return }
    if appModel.overlay == .agentPalette {
      appModel.agentPalette?.focus()
      return
    }
    let p = AgentPaletteModel(localization: localization)
    p.onLaunch = { [weak self] agent in
      self?.dismissPalette()
      self?.launch(agent)
    }
    p.onSetDefault = { [weak self] agent in
      self?.onSetDefault?(agent.command)
      self?.reloadPalette()
    }
    p.onDismiss = { [weak self] in self?.dismissPalette() }
    appModel.agentPalette = p
    appModel.overlay = .agentPalette
    reloadPalette()
    p.focus()
  }

  /// 初回の外部 CLI 検出を一度でも完了したか。
  var hasResolvedCatalog: Bool { catalog.hasResolved }

  /// PATH 上で検出済みの（インストール済み）agent コマンド一覧。設定パレットの `detectedAgents`
  /// （実効カスタム起動コマンドとの和集合を作る入力）に使う。
  var detectedCommands: [String] { catalog.agents.map(\.command) }

  /// PATH 上で検出済みの agent（command＋解決済み絶対 path）一覧。
  /// 検出未完了なら空配列。
  var detectedAgents: [AgentCLI] { catalog.agents }

  /// アクティブ WS で起動可能な GUI 起動候補一覧（PATH 検出 ∪ 実効カスタム起動コマンド＋末尾 `harness`）。
  var availableAgents: [AgentLaunchOption] {
    availableAgentsProvider?()
      ?? (catalog.agents.map {
        .cli(ResolvedAgent(command: $0.command, source: .detected(path: $0.path)))
      } + [.harness])
  }

  /// 外部 CLI の初回検出完了前で、`harness` への自動確定を待つべき過渡状態か。
  static func isInitialCLIDetectionPending(
    hasResolvedCatalog: Bool,
    hasCLI: Bool,
    configuredDefault: String?
  ) -> Bool {
    !hasResolvedCatalog && !hasCLI && configuredDefault != AgentLaunchOption.harnessCommand
  }

  /// 指定設定と検出済み CLI から GUI 起動候補・既定・初回検出待ちを一括解決する単一純関数。
  static func resolveGUIState(
    detected: [AgentCLI],
    settings: EffectiveSettings,
    hasResolvedCatalog: Bool
  ) -> AgentLaunchResolution {
    let options =
      AgentCatalog.availableAgents(detected: detected, settings: settings)
      .map(AgentLaunchOption.cli) + [.harness]
    return resolveGUIState(
      options: options,
      configuredDefault: settings[SettingKeys.defaultAgent],
      hasResolvedCatalog: hasResolvedCatalog
    )
  }

  /// 組み立て済みの GUI 起動候補と設定値から既定・初回検出待ちを解決する単一純関数。
  static func resolveGUIState(
    options: [AgentLaunchOption],
    configuredDefault: String?,
    hasResolvedCatalog: Bool
  ) -> AgentLaunchResolution {
    let isDetecting = isInitialCLIDetectionPending(
      hasResolvedCatalog: hasResolvedCatalog,
      hasCLI: options.contains(where: \.isCLI),
      configuredDefault: configuredDefault
    )
    let defaultOption: AgentLaunchOption?
    if isDetecting {
      defaultOption = nil
    } else if let command = resolveDefault(
      configured: configuredDefault, available: options.map(\.command))
    {
      defaultOption = options.first { $0.command == command }
    } else {
      defaultOption = nil
    }
    return AgentLaunchResolution(
      options: options,
      defaultOption: defaultOption,
      isDetecting: isDetecting
    )
  }

  /// エージェントタブへ引き継ぐ環境（検出に使ったのと同じ PATH）。launch と同じ解決を保証する。
  var launchEnvironment: [String: String] { ["PATH": ShellPATH.shared.value()] }

  /// デフォルト解決の規則（SSOT）: 設定値が利用可能集合に含まれるならそれ、無ければ利用可能順の先頭。
  /// 実起動（launchDefault）・起動パレットの ●・設定パレットの ●/ハイライトが同じこの 1 規則を読む
  /// （「現在のデフォルト」のキーを 1 つに保つ）。
  static func resolveDefault(configured: String?, available: [String]) -> String? {
    available.first(where: { $0 == configured }) ?? available.first
  }

  /// アクティブ WS の GUI 起動候補・既定・初回検出待ちの現在解決結果。
  var guiState: AgentLaunchResolution {
    Self.resolveGUIState(
      options: availableAgents,
      configuredDefault: configuredDefault?(),
      hasResolvedCatalog: catalog.hasResolved
    )
  }

  /// 解決済みデフォルトの command。初回検出の過渡状態では nil。
  var resolvedDefaultCommand: String? {
    guiState.defaultCommand
  }

  /// 解決済みデフォルト（実際に Cmd+Shift+C で起動される候補）。
  private func resolvedDefault() -> AgentLaunchOption? {
    guiState.defaultOption
  }

  /// 環境には解決済みの PATH を渡す（エージェントの子プロセスにも検出時と同じ解決を保証）。
  private func launch(_ option: AgentLaunchOption) {
    onLaunch?(option, launchEnvironment)
  }

  /// 起動時のプラグイン同期。`.app` 同梱があれば毎回安定パスへ実体化し（claude はここをライブ参照
  /// するので同梱の更新がそのまま届く。codex / agy は導入時にコピーを取るため、届くのは次に
  /// 登録し直したときになる）、オンボーディングを出さない経路では、実体化した中身の指紋が最後に
  /// 登録できた指紋と違うときだけ `install.sh` を無音で走らせる（codex / agy のコピーを今の中身へ
  /// 置き換える）。登録しないインスタンス（隔離起動）は実体化もしない——実体化を読むのは登録だけで、隔離起動の
  /// タブの agent は常用の Orbe が登録したプラグインで動く。同梱が無い（`swift run` 等）なら実体化が nil を返すので
  /// そこで止まる。
  func syncAgentPluginOnLaunch() {
    guard registersPlugin, let dir = AgentPluginInstaller.materializeStablePlugin() else { return }
    materializedPluginDir = dir
    // オンボーディングを出す経路では登録もオンボーディングが担う（install.sh の二重実行を防ぐ）。
    let state = AppStatePersistence.load()
    guard state?.agentPluginsInstalled == true,
      let name = AgentPluginInstaller.pluginName(in: dir),
      let digest = AgentPluginInstaller.digest(of: dir),
      state?.registeredAgentPluginDigest != digest
    else { return }
    // 記録するのは「1 つ以上登録できて、1 つも失敗しなかった」ときだけ。指紋が一致する限り
    // 二度と走らないので、1 件も登録できていない完了を記録すると恒久的に無効化される。
    var registered = false
    var failed = false
    installProc = AgentPluginInstaller.run(
      pluginDir: dir, pluginName: name, shellPATH: ShellPATH.shared.value(),
      onEvent: { event in
        if case .done(_, let ok) = event { if ok { registered = true } else { failed = true } }
      },
      onComplete: { [weak self] in
        self?.installProc = nil
        guard registered, !failed else { return }
        AppStatePersistence.update { $0.registeredAgentPluginDigest = digest }
      })
  }

  /// 初回起動オンボーディングを出す。検出 CLI を見せてデフォルトを選ばせ、エージェント
  /// プラグインを per-CLI 進捗付きで導入する。登録しないインスタンス（隔離起動）・`.app` 同梱が無い
  /// （`swift run` 等）・既に導入し切っている（フラグ）なら何もしない。
  func showOnboardingIfNeeded() {
    guard registersPlugin, let appModel,
      AppStatePersistence.load()?.agentPluginsInstalled != true,
      AgentPluginInstaller.bundledPluginDir != nil
    else { return }
    catalog.refresh()
    let m = OnboardingModel()
    m.detecting = !catalog.hasResolved
    m.setCommands(catalog.agents.map(\.command))
    m.onBegin = { [weak self] in self?.beginOnboardingInstall() }
    appModel.onboarding = m
    appModel.overlay = .onboarding
    m.focus()
  }

  /// 「始める」押下。選択中のデフォルトを保存し、導入を per-CLI 進捗で走らせる。
  /// 検出ゼロ（agent==nil）＝導入を 1 件も走らせていないので、導入済みフラグは立てずに閉じる
  /// （次回起動で再検出・再提示＝CLI を入れてからのリトライ余地を残す）。
  private func beginOnboardingInstall() {
    guard let model = appModel?.onboarding else { return }
    let agent =
      catalog.agents.indices.contains(model.selected) ? catalog.agents[model.selected] : nil
    guard let agent else {
      dismissOnboarding()
      return
    }
    // 登録するのは ephemeral バンドルではなく起動時に実体化した安定パス。
    guard let stableDir = materializedPluginDir,
      let name = AgentPluginInstaller.pluginName(in: stableDir),
      let digest = AgentPluginInstaller.digest(of: stableDir)
    else {
      dismissOnboarding()
      return
    }
    onSetGlobalDefault?(agent.command)
    model.beginInstalling()
    installProc = AgentPluginInstaller.run(
      pluginDir: stableDir, pluginName: name, shellPATH: ShellPATH.shared.value(),
      onEvent: { [weak self] event in
        switch event {
        case .start(let cli): self?.appModel?.onboarding?.setStatus(cli, .installing)
        case .done(let cli, let ok):
          self?.appModel?.onboarding?.setStatus(cli, ok ? .done : .failed)
        case .skip(let cli): self?.appModel?.onboarding?.setStatus(cli, .skipped)
        }
      },
      onComplete: { [weak self] in self?.completeOnboarding(digest: digest) })
  }

  /// 導入完了。1 つ以上導入できて失敗 CLI が無ければ導入済みフラグと登録できた中身の指紋を書き
  /// （再提示・再登録の防止）、進捗を見せてから閉じる。1 件も導入できなかった／失敗があれば
  /// 書かず、次回起動で再表示＝自動リトライさせる（install.sh は冪等）。
  private func completeOnboarding(digest: String) {
    if let model = appModel?.onboarding, model.hasInstalls, !model.hasFailures {
      AppStatePersistence.update {
        $0.agentPluginsInstalled = true
        $0.registeredAgentPluginDigest = digest
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.dismissOnboarding()
    }
  }

  private func dismissOnboarding() {
    installProc = nil
    // 遅延 dismiss（completeOnboarding の 1 秒後）の間に別 overlay へ置換されていたら、
    // 自分のモデルだけ片付けて表示・フォーカスは触らない（単一 overlay enum の越境クローズを防ぐ）。
    let owned = appModel?.overlay == .onboarding
    appModel?.onboarding = nil
    guard owned else { return }
    appModel?.overlay = .none
    onDismissPalette?()
  }

  /// 永続から復元した agent セッションを resume 起動の (command, env) に解決する（`firstInput` は会話の最初の入力）。
  /// `customCommand` が指定されていれば PATH 未検出でも `.custom` で再開する。未指定ならタブへ渡すのと同じ
  /// PATH で絶対パスへ解く。未対応 agent・解決不能なら nil（呼び出し側は素のシェルで復元）。
  func resumeSpawn(
    for session: AgentSession, customCommand: String? = nil, firstInput: String? = nil
  ) -> (command: String, env: [String: String])? {
    let env = launchEnvironment
    guard let sessionId = session.sessionId else { return nil }
    let agent: ResolvedAgent
    if let customCommand {
      agent = ResolvedAgent(
        command: session.command,
        source: .custom(command: customCommand, detectedPath: nil))
    } else if let detectedPath = AgentCatalog.resolve(in: env["PATH"] ?? "").first(where: {
      $0.command == session.command
    })?.path {
      agent = ResolvedAgent(command: session.command, source: .detected(path: detectedPath))
    } else {
      return nil
    }
    guard
      let command = AgentCatalog.resumeCommand(agent, sessionId: sessionId, firstInput: firstInput)
    else { return nil }
    return (command, env)
  }

  /// 検出完了の単一窓口。提示中の onboarding／palette 双方の検出中表示を解いて結果へ差し替える。
  private func handleResolved() {
    if let m = appModel?.onboarding {
      m.setCommands(catalog.agents.map(\.command))
      m.detecting = false
    }
    if appModel?.agentPalette != nil {
      reloadPalette()
    }
  }

  private func reloadPalette() {
    let state = guiState
    appModel?.agentPalette?.setAgents(
      state.options, defaultCommand: state.defaultCommand, isDetecting: state.isDetecting)
  }

  private func dismissPalette() {
    appModel?.overlay = .none
    appModel?.agentPalette = nil
    onDismissPalette?()
  }
}
