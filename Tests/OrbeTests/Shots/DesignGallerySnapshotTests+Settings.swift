import OrbeSound
import SwiftUI
import XCTest

@testable import Orbe

/// 設定パレットの gallery（ファイル分割の拡張。本体の型サイズ上限を守るため +Attention / +Update と
/// 同じ分け方）。撮り方・出力先・カードの地は本体（`DesignGallerySnapshotTests`）から引き継ぐ。
extension DesignGallerySnapshotTests {

  /// 設定パレット（Cmd+,）root / テーマ / 通知音サブパレット。本物の SettingsPaletteModel が render へ
  /// 立て下げた状態を Light/Dark で撮る（遷移過程は flow の settings_palette 系が担う）。
  func renderSettingsPaletteSnapshots(dir: URL, cardSize: NSSize) throws {
    // root は WS 上書きありで撮る＝「（この WS では …）」注記（muted 補足）が主値より弱く読めるか、
    // 選択行の tint 塗りの上でも読めるかを両 appearance で見る。
    let settingsRoot = settingsPaletteModel(
      overrideFontSize: 16, overrideTheme: .dark,
      claudeCommand: "CLAUDE_CONFIG_DIR=~/.claude-work claude --dangerously-skip-permissions",
      overrideClaudeCommand: "claude")
    let rootStage = NSSize(width: 500, height: 520)
    try writePNG(
      paletteSnapshot(settingsRoot.render, canvas: rootStage), size: rootStage,
      name: "palette_settings_root.png", dir: dir)

    // root の「エージェントの起動コマンド」行を選んだ状態（選択 tint の上での要約＋WS 上書き注記の可読性）。
    let settingsRootAgentCmd = settingsPaletteModel(
      overrideFontSize: 16, overrideTheme: .dark,
      claudeCommand: "CLAUDE_CONFIG_DIR=~/.claude-work claude --dangerously-skip-permissions",
      overrideClaudeCommand: "claude")
    settingsRootAgentCmd.render.selected = agentLaunchCommandsRow(in: settingsRootAgentCmd)
    try writePNG(
      paletteSnapshot(settingsRootAgentCmd.render, canvas: rootStage), size: rootStage,
      name: "palette_settings_root_agent_cmd.png", dir: dir)

    // 設定行の下端（この後に言語行が続く）。一覧は上限 320 で内部スクロールに入るため、音量からの
    // 末尾の行は選択をそこへ置かないと画に出ない。stepper の行（音量・表示時間・自動化の保持）が
    // 同じ「ラベル␣␣値＋単位」で並ぶか、最長になる WS 上書き注記つきの行が 500 幅に収まるかを見る。
    let settingsTail = settingsPaletteModel(overrideNotificationDuration: 180)
    settingsTail.render.selected =
      settingsTail.rootRowIndex(for: .automationEventRetentionDays) ?? 0
    try writePNG(
      paletteSnapshot(settingsTail.render, canvas: rootStage), size: rootStage,
      name: "palette_settings_root_tail.png", dir: dir)

    let settingsTheme = settingsPaletteModel()
    settingsTheme.render.selected = settingsTheme.rootRowIndex(for: .theme) ?? 0
    settingsTheme.render.onActivate()  // 潜る → Auto/Dark/Light の固定3択・● が実効値 Auto
    try writePNG(
      paletteSnapshot(settingsTheme.render, canvas: cardSize), size: cardSize,
      name: "palette_settings_theme.png", dir: dir)

    try renderNotificationSoundSnapshots(dir: dir, cardSize: cardSize)

    // 自動化の保持の 3 行（回数・日数・追記の日数）。一覧は上限 320 で内部スクロールに入るので、選択を 3 行目（追記の日数）に
    // 置いて 3 行を画に出し、単位の付いた値を両言語で見る。
    for language in [Language.ja, .en] {
      let automation = settingsPaletteModel(language: language)
      automation.render.selected =
        automation.rootRowIndex(for: .automationEventRetentionDays) ?? 0
      try writePNG(
        paletteSnapshot(automation.render, canvas: rootStage), size: rootStage,
        name: "palette_settings_root_automation\(language == .ja ? "" : "_en").png", dir: dir)
    }

    try renderAgentLaunchCommandSnapshots(dir: dir)
    try renderHarnessSettingsSnapshots(dir: dir)
    try renderHarnessCatalogGallerySnapshots(dir: dir)
    try renderHarnessAdaptersGallerySnapshots(dir: dir)
    try renderPaletteFitSnapshots(dir: dir)
  }

  private func renderNotificationSoundSnapshots(dir: URL, cardSize: NSSize) throws {
    // 通知音: リスト直上のセグメント（試聴対象）・鳴る条件の一文・試聴中の行の EQ。
    // EQ を画に出すため、潜った後に選択を動かして試聴を起こす（入場では鳴らない＝EQ も出ない）。
    // EQ の位相は撮影時刻で決まるが、3 本の位相差が 0/0.15/0.3 あるのでどの瞬間でも高い棒が混じり、
    // 形と色は読める（working スピナーと同じ扱い＝止めない）。一方**消灯**は撮影中に起きると EQ が
    // 画から消えるので予約を止め、点く行も音案を張って `NotificationSound.default` から独立させる。
    // 一覧は末尾まで送って「カスタム」行が写る状態で撮る（12 案は上に全部並んでいる）。
    // 取り込み済み＝補足に元ファイル名が出て、● と初期ハイライトもこの行に乗る。
    let settingsSound = settingsPaletteModel(
      notificationSound: .custom, customDone: importedSource)
    settingsSound.schedulePreviewEnd = { _, _ in }
    settingsSound.render.selected = settingsSound.rootRowIndex(for: .notificationSound) ?? 0
    settingsSound.render.onActivate()  // 潜る（● はカスタム行＝入場の着地もそこ）
    settingsSound.render.place(12)  // 一度離れる（入場行のままでは選択が動かず試聴が起きない）
    settingsSound.render.onDown()  // ↓ でカスタム行へ戻って試聴 → この行に EQ・補足・● が揃う
    let soundStage = NSSize(width: 500, height: 460)
    try writePNG(
      paletteSnapshot(settingsSound.render, canvas: soundStage), size: soundStage,
      name: "palette_settings_sound.png", dir: dir)

    // カスタム設定サブ: 完了は取り込み済み・入力待ちは「（完了と同じ）」の無効行・トグルはオン。
    // 無効行が主値より弱く読めるか、フォーム面（● 無し）が一覧の面と混ざって見えないかを両 appearance で見る。
    let settingsSoundCustom = settingsPaletteModel(
      notificationSound: .custom, customDone: importedSource)
    settingsSoundCustom.schedulePreviewEnd = { _, _ in }
    settingsSoundCustom.render.selected =
      settingsSoundCustom.rootRowIndex(for: .notificationSound) ?? 0
    settingsSoundCustom.render.onActivate()  // 通知音サブ
    settingsSoundCustom.render.selected = 13  // カスタム行
    _ = settingsSoundCustom.render.onRight()  // カスタム設定サブ
    try writePNG(
      paletteSnapshot(settingsSoundCustom.render, canvas: cardSize), size: cardSize,
      name: "palette_settings_sound_custom.png", dir: dir)
  }

  /// エージェントの起動コマンド編集画面の全状態（通常カスタム・警告・エラー・WS 上書き・低窓収まり）。
  private func renderAgentLaunchCommandSnapshots(dir: URL) throws {
    let stage = NSSize(width: 500, height: 480)
    let longClaude = "CLAUDE_CONFIG_DIR=~/.claude-work claude --dangerously-skip-permissions"

    // 通常カスタム: 長いコマンドの 2 行折り返し・塗り丸・新規/再開プレビュー＋--resume <id> チップ。
    let custom = settingsPaletteModel(claudeCommand: longClaude)
    drillIntoAgentLaunchCommands(custom)
    try writePNG(
      paletteSnapshot(custom.render, canvas: stage), size: stage,
      name: "palette_settings_agent_cmd_custom.png", dir: dir)

    // 警告状態: codex の --no-daemon 欠落・警告バナー・未保存輪ドット＋「未保存」バッジ。
    let warning = settingsPaletteModel(claudeCommand: longClaude)
    drillIntoAgentLaunchCommands(warning)
    warning.agentLaunchCommandEditor?.selectTab("codex")
    warning.agentLaunchCommandEditor?.currentDraft = "codex --full-auto"
    try writePNG(
      paletteSnapshot(warning.render, canvas: stage), size: stage,
      name: "palette_settings_agent_cmd_warning.png", dir: dir)

    // エラー状態: 未閉じ引用符・赤枠・エラーバナー・減光プレビュー＋「構文エラー」。
    let syntaxError = settingsPaletteModel()
    drillIntoAgentLaunchCommands(syntaxError)
    syntaxError.agentLaunchCommandEditor?.currentDraft = "claude --model \"opus"
    try writePNG(
      paletteSnapshot(syntaxError.render, canvas: stage), size: stage,
      name: "palette_settings_agent_cmd_error.png", dir: dir)

    // workspace スコープ上書き: 「この workspace · 上書き」ピル・「✓ 保存済み」バッジ・グローバル値併記。
    let workspace = settingsPaletteModel(
      claudeCommand: "claude --dangerously-skip-permissions")
    workspace.render.selected = 0
    workspace.render.onActivate()  // workspace スコープへ
    drillIntoAgentLaunchCommands(workspace)
    workspace.agentLaunchCommandEditor?.currentDraft = "claude"
    workspace.agentLaunchCommandEditor?.confirm()
    try writePNG(
      paletteSnapshot(workspace.render, canvas: stage), size: stage,
      name: "palette_settings_agent_cmd_workspace.png", dir: dir)

    // 低い窓での収まり: PaletteOverlay 経由でタブバー固定＋本文スクロール＋フッター維持。
    let lowStages: [(name: String, stage: NSSize)] = [
      ("palette_fit_agent_cmd_low", NSSize(width: 640, height: 360)),
      ("palette_fit_agent_cmd_tiny", NSSize(width: 640, height: 270)),
    ]
    for (name, lowStage) in lowStages {
      let low = settingsPaletteModel(claudeCommand: longClaude)
      drillIntoAgentLaunchCommands(low)
      low.agentLaunchCommandEditor?.selectTab("codex")
      low.agentLaunchCommandEditor?.currentDraft = "codex --full-auto"
      try writePNG(
        paletteOverlaySnapshot(low.render, canvas: lowStage), size: lowStage,
        name: "\(name).png", dir: dir)
    }
  }

  private func agentLaunchCommandsRow(in settings: SettingsPaletteModel) -> Int {
    settings.rootRows.firstIndex {
      if case .agentLaunchCommands = $0 { true } else { false }
    } ?? 0
  }

  private func drillIntoAgentLaunchCommands(_ settings: SettingsPaletteModel) {
    settings.render.selected = agentLaunchCommandsRow(in: settings)
    settings.render.onActivate()
  }

  /// 低い窓での収まり。**最も背の高い面（通知音＝セグメント＋一文＋多数行）を overlay ごと**
  /// 3 段のステージで撮り、リストだけが縮んでヘッダ・セグメント・一文・ヒントが最後まで残ることを見る。
  /// overlay を通すのは、上端アンカーが 66:16 の比を保って譲る様子がここでしか出ないため。
  /// ステージ高はこの面の chrome 実測（143）から、収まり／縮み／退化域の手前が 1 枚ずつ出るよう選ぶ。
  private func renderPaletteFitSnapshots(dir: URL) throws {
    let stages: [(name: String, stage: NSSize)] = [
      // 収まり: リストが数行残り、上端アンカーは定位置（66）のまま。
      ("palette_fit_sound_low", NSSize(width: 640, height: 360)),
      // 縮み: リストが 1 行まで詰まる。ヒントは読める。
      ("palette_fit_sound_tiny", NSSize(width: 640, height: 270)),
      // 退化域の手前: リストが消え chrome だけが残り、上下の余白が 66:16 の比のまま詰まる。
      ("palette_fit_sound_floor", NSSize(width: 640, height: 200)),
    ]
    for (name, stage) in stages {
      let sound = settingsPaletteModel(
        notificationSound: .preset(.glass), customDone: importedSource)
      sound.schedulePreviewEnd = { _, _ in }
      sound.render.selected = sound.rootRowIndex(for: .notificationSound) ?? 0
      sound.render.onActivate()  // 潜る
      try writePNG(
        paletteOverlaySnapshot(sound.render, canvas: stage), size: stage, name: "\(name).png",
        dir: dir)
    }
  }

  /// 取り込み済みカスタム音源の見本（実ファイルは要らない——行の表示に出るのはメタデータだけ）。
  private var importedSource: CustomSoundSource {
    CustomSoundSource(file: "9f2c.wav", name: "sonar-ping.mp3", duration: 1.83)
  }

  /// 設定パレット gallery 用の実モデル（flow の testSettingsPalette と同じ初期値）。
  private func settingsPaletteModel(
    overrideFontSize: Int? = nil, overrideTheme: ThemeMode? = nil,
    notificationSound: AgentSoundChoice? = nil, customDone: CustomSoundSource? = nil,
    overrideNotificationDuration: Int? = nil, claudeCommand: String? = nil,
    overrideClaudeCommand: String? = nil, language: Language = .ja
  ) -> SettingsPaletteModel {
    var global = SettingsLayer()
    global[SettingKeys.fontSize] = 14
    global[SettingKeys.backgroundOpacity] = 90
    global[SettingKeys.backgroundBlur] = false
    global[SettingKeys.cursorStyleBlink] = false
    global[SettingKeys.defaultAgent] = "claude"
    global[SettingKeys.agentCommandClaude] = claudeCommand
    global[SettingKeys.notificationSound] = notificationSound
    global[SettingKeys.notificationSoundCustomDone] = customDone
    var override = SettingsLayer()
    override[SettingKeys.fontSize] = overrideFontSize
    override[SettingKeys.theme] = overrideTheme
    override[SettingKeys.agentCommandClaude] = overrideClaudeCommand
    override[SettingKeys.menuBarNotificationDuration] = overrideNotificationDuration
    return SettingsPaletteModel(
      values: ScopedSettingsValues(global: global, override: override),
      fontNames: ["Menlo", "Monaco", "SF Mono"],
      agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: language))
  }
}
