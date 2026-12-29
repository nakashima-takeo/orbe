import OrbeSound
import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {

  func renderSettingsPaletteSnapshots(dir: URL, cardSize: NSSize) throws {
    let settingsRoot = settingsPaletteModel(
      overrideFontSize: 16, overrideTheme: .dark,
      claudeCommand: "CLAUDE_CONFIG_DIR=~/.claude-work claude --dangerously-skip-permissions",
      overrideClaudeCommand: "claude")
    let rootStage = NSSize(width: 500, height: 520)
    try writePNG(
      paletteSnapshot(settingsRoot.render, canvas: rootStage), size: rootStage,
      name: "palette_settings_root.png", dir: dir)

    let settingsRootAgentCmd = settingsPaletteModel(
      overrideFontSize: 16, overrideTheme: .dark,
      claudeCommand: "CLAUDE_CONFIG_DIR=~/.claude-work claude --dangerously-skip-permissions",
      overrideClaudeCommand: "claude")
    settingsRootAgentCmd.render.selected = agentLaunchCommandsRow(in: settingsRootAgentCmd)
    try writePNG(
      paletteSnapshot(settingsRootAgentCmd.render, canvas: rootStage), size: rootStage,
      name: "palette_settings_root_agent_cmd.png", dir: dir)

    let settingsTail = settingsPaletteModel(overrideNotificationDuration: 180)
    settingsTail.render.selected =
      settingsTail.rootRowIndex(for: .scmAutoFetch) ?? 0
    try writePNG(
      paletteSnapshot(settingsTail.render, canvas: rootStage), size: rootStage,
      name: "palette_settings_root_tail.png", dir: dir)

    let settingsTheme = settingsPaletteModel()
    settingsTheme.render.selected = settingsTheme.rootRowIndex(for: .theme) ?? 0
    settingsTheme.render.onActivate()
    try writePNG(
      paletteSnapshot(settingsTheme.render, canvas: cardSize), size: cardSize,
      name: "palette_settings_theme.png", dir: dir)

    try renderNotificationSoundSnapshots(dir: dir, cardSize: cardSize)

    try renderAgentLaunchCommandSnapshots(dir: dir)
    try renderHarnessSettingsSnapshots(dir: dir)
    try renderHarnessAdaptersGallerySnapshots(dir: dir)
    try renderPaletteFitSnapshots(dir: dir)
  }

  private func renderNotificationSoundSnapshots(dir: URL, cardSize: NSSize) throws {
    let settingsSound = settingsPaletteModel(
      notificationSound: .custom, customDone: importedSource)
    settingsSound.schedulePreviewEnd = { _, _ in }
    settingsSound.render.selected = settingsSound.rootRowIndex(for: .notificationSound) ?? 0
    settingsSound.render.onActivate()
    settingsSound.render.place(12)
    settingsSound.render.onDown()
    let soundStage = NSSize(width: 500, height: 460)
    try writePNG(
      paletteSnapshot(settingsSound.render, canvas: soundStage), size: soundStage,
      name: "palette_settings_sound.png", dir: dir)

    let settingsSoundCustom = settingsPaletteModel(
      notificationSound: .custom, customDone: importedSource)
    settingsSoundCustom.schedulePreviewEnd = { _, _ in }
    settingsSoundCustom.render.selected =
      settingsSoundCustom.rootRowIndex(for: .notificationSound) ?? 0
    settingsSoundCustom.render.onActivate()
    settingsSoundCustom.render.selected = 13
    _ = settingsSoundCustom.render.onRight()
    try writePNG(
      paletteSnapshot(settingsSoundCustom.render, canvas: cardSize), size: cardSize,
      name: "palette_settings_sound_custom.png", dir: dir)
  }

  private func renderAgentLaunchCommandSnapshots(dir: URL) throws {
    let stage = NSSize(width: 500, height: 480)
    let longClaude = "CLAUDE_CONFIG_DIR=~/.claude-work claude --dangerously-skip-permissions"

    let custom = settingsPaletteModel(claudeCommand: longClaude)
    drillIntoAgentLaunchCommands(custom)
    try writePNG(
      paletteSnapshot(custom.render, canvas: stage), size: stage,
      name: "palette_settings_agent_cmd_custom.png", dir: dir)

    let warning = settingsPaletteModel(claudeCommand: longClaude)
    drillIntoAgentLaunchCommands(warning)
    warning.agentLaunchCommandEditor?.selectTab("codex")
    warning.agentLaunchCommandEditor?.currentDraft = "codex --full-auto"
    try writePNG(
      paletteSnapshot(warning.render, canvas: stage), size: stage,
      name: "palette_settings_agent_cmd_warning.png", dir: dir)

    let syntaxError = settingsPaletteModel()
    drillIntoAgentLaunchCommands(syntaxError)
    syntaxError.agentLaunchCommandEditor?.currentDraft = "claude --model \"opus"
    try writePNG(
      paletteSnapshot(syntaxError.render, canvas: stage), size: stage,
      name: "palette_settings_agent_cmd_error.png", dir: dir)

    let workspace = settingsPaletteModel(
      claudeCommand: "claude --dangerously-skip-permissions")
    workspace.render.selected = 0
    workspace.render.onActivate()
    drillIntoAgentLaunchCommands(workspace)
    workspace.agentLaunchCommandEditor?.currentDraft = "claude"
    workspace.agentLaunchCommandEditor?.confirm()
    try writePNG(
      paletteSnapshot(workspace.render, canvas: stage), size: stage,
      name: "palette_settings_agent_cmd_workspace.png", dir: dir)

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

  private func renderPaletteFitSnapshots(dir: URL) throws {
    let stages: [(name: String, stage: NSSize)] = [
      ("palette_fit_sound_low", NSSize(width: 640, height: 360)),
      ("palette_fit_sound_tiny", NSSize(width: 640, height: 270)),
      ("palette_fit_sound_floor", NSSize(width: 640, height: 200)),
    ]
    for (name, stage) in stages {
      let sound = settingsPaletteModel(
        notificationSound: .preset(.glass), customDone: importedSource)
      sound.schedulePreviewEnd = { _, _ in }
      sound.render.selected = sound.rootRowIndex(for: .notificationSound) ?? 0
      sound.render.onActivate()
      try writePNG(
        paletteOverlaySnapshot(sound.render, canvas: stage), size: stage, name: "\(name).png",
        dir: dir)
    }
  }

  private var importedSource: CustomSoundSource {
    CustomSoundSource(file: "9f2c.wav", name: "sonar-ping.mp3", duration: 1.83)
  }

  private func settingsPaletteModel(
    overrideFontSize: Int? = nil, overrideTheme: ThemeMode? = nil,
    notificationSound: AgentSoundChoice? = nil, customDone: CustomSoundSource? = nil,
    overrideNotificationDuration: Int? = nil, claudeCommand: String? = nil,
    overrideClaudeCommand: String? = nil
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
      localization: LocalizationStore(language: .ja))
  }
}
