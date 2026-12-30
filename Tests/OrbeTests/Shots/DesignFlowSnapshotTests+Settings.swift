import OrbeSound
import SwiftUI
import XCTest

@testable import Orbe

private let settingsFlowCardSize = NSSize(width: 500, height: 320)

extension DesignFlowSnapshotTests {
  func testSettingsPalette() throws {
    var global = SettingsLayer()
    global[SettingKeys.fontSize] = 14
    global[SettingKeys.backgroundOpacity] = 90
    global[SettingKeys.backgroundBlur] = false
    global[SettingKeys.cursorStyleBlink] = false
    global[SettingKeys.defaultAgent] = "claude"
    let settings = SettingsPaletteModel(
      values: ScopedSettingsValues(global: global),
      fontNames: ["Menlo", "Monaco", "SF Mono"],
      agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja))
    try flow(
      "settings_palette", size: settingsFlowCardSize,
      render: { paletteSnapshot(settings.render, canvas: settingsFlowCardSize) },
      steps: [
        ("root", {}),
        (
          "theme",
          {
            settings.render.selected = settings.rootRowIndex(for: .theme) ?? 0
            settings.render.onActivate()
          }
        ),
        (
          "theme_dark",
          {
            settings.render.onDown()
            settings.render.onActivate()
          }
        ),
        (
          "theme_again",
          {
            settings.render.onActivate()
          }
        ),
        (
          "agent",
          {
            settings.render.onEscape()
            settings.render.selected = settings.rootRowIndex(for: .defaultAgent) ?? 0
            settings.render.onActivate()
          }
        ),
        (
          "font",
          {
            settings.render.onEscape()
            settings.render.selected = settings.rootRowIndex(for: .fontFamily) ?? 0
            settings.render.onActivate()
          }
        ),
      ])
  }

  func testSettingsPaletteOverride() throws {
    var global = SettingsLayer()
    global[SettingKeys.fontSize] = 14
    global[SettingKeys.backgroundOpacity] = 90
    global[SettingKeys.backgroundBlur] = false
    global[SettingKeys.cursorStyleBlink] = true
    global[SettingKeys.defaultAgent] = "claude"
    var override = SettingsLayer()
    override[SettingKeys.fontSize] = 16
    override[SettingKeys.backgroundOpacity] = 75
    override[SettingKeys.theme] = .dark
    override[SettingKeys.fontFamily] = "JetBrainsMono Nerd Font Mono"
    let settings = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: global, override: override),
      fontNames: [
        "JetBrainsMono Nerd Font Mono", "0xProto Nerd Font Propo", "Menlo", "SF Mono",
      ],
      agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja))
    let overrideStage = NSSize(width: 500, height: 360)
    try flow(
      "settings_palette_override", size: overrideStage,
      render: { paletteSnapshot(settings.render, canvas: overrideStage) },
      steps: [
        ("global", {}),
        (
          "workspace",
          {
            settings.render.selected = 0
            settings.render.onActivate()
          }
        ),
        (
          "font",
          {
            settings.render.selected = settings.rootRowIndex(for: .fontFamily) ?? 0
            settings.render.onActivate()
          }
        ),
      ])
  }

  func testSettingsPaletteSound() throws {
    let settings = soundFlowModel()
    let soundStage = NSSize(width: 500, height: 460)
    try flow(
      "settings_palette_sound", size: soundStage,
      render: { paletteSnapshot(settings.render, canvas: soundStage) },
      steps: [
        ("root", {}),
        (
          "sound",
          {
            settings.render.selected = settings.rootRowIndex(for: .notificationSound) ?? 0
            settings.render.onActivate()
          }
        ),
        ("preview", { settings.render.onDown() }),
        ("waiting", { _ = settings.render.onTab() }),
        ("tab_click", { settings.render.onTapSegment(0) }),
      ] + customSoundSteps(settings))
  }

  private func customSoundSteps(_ settings: SettingsPaletteModel)
    -> [(label: String, action: () -> Void)]
  {
    let doneName = "sonar-ping.mp3"
    let badName = "field-recording-2026-08-21-take-07-master.aiff"
    func stub(_ name: String, _ result: Result<CustomSoundSource, SoundFileImporter.ImportError>) {
      settings.pickSoundFile = { URL(fileURLWithPath: "/tmp/" + name) }
      settings.importSoundFile = { _ in result }
    }
    return [
      (
        "custom",
        {
          settings.render.selected = 13
          _ = settings.render.onRight()
        }
      ),
      (
        "imported",
        {
          stub(
            doneName, .success(CustomSoundSource(file: "9f2c.wav", name: doneName, duration: 1.83)))
          settings.render.onActivate()
        }
      ),
      (
        "same_as_done_off",
        {
          settings.render.selected = 2
          settings.render.onActivate()
        }
      ),
      (
        "import_failed",
        {
          stub(badName, .failure(.unreadable))
          settings.render.selected = settings.soundCustomRowIndex(.doneSource)
          settings.render.onActivate()
        }
      ),
      (
        "root_volume",
        {
          settings.render.onEscape()
          settings.render.onActivate()
          settings.render.selected = settings.rootRowIndex(for: .notificationSoundVolume) ?? 0
          _ = settings.render.onRight()
        }
      ),
    ]
  }

  private func soundFlowModel() -> SettingsPaletteModel {
    var global = SettingsLayer()
    global[SettingKeys.fontSize] = 14
    global[SettingKeys.defaultAgent] = "claude"
    global[SettingKeys.notificationSound] = .preset(.glass)
    let settings = SettingsPaletteModel(
      values: ScopedSettingsValues(global: global),
      fontNames: ["Menlo", "Monaco", "SF Mono"],
      agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja))
    settings.schedulePreviewEnd = { _, _ in }
    return settings
  }

  func testSettingsPaletteLoginItem() throws {
    let backend = FakeLoginItemBackend(status: .off)
    let settings = SettingsPaletteModel(
      values: ScopedSettingsValues(global: SettingsLayer()),
      fontNames: [], agents: ["claude"],
      localization: LocalizationStore(language: .ja),
      update: UpdateState(currentVersion: "0.9.0"),
      loginItem: LoginItem(backend: backend, queue: backend.queue),
      cmdTapPermissionGranted: { true })
    let stage = NSSize(width: 640, height: 520)
    try flow(
      "settings_palette_login_item", size: stage,
      render: { paletteOverlaySnapshot(settings.render, canvas: stage) },
      appearances: [true, false],
      steps: [
        ("reading", { settings.render.selected = settings.rootRowIndex(for: .loginItem) ?? 0 }),
        (
          "off",
          {
            settings.loginItem?.refresh()
            backend.waitForResults()
          }
        ),
        (
          "on",
          {
            settings.render.onActivate()
            backend.waitForResults()
          }
        ),
        (
          "change_failed",
          {
            backend.statusAfterUnregister = nil
            settings.render.onActivate()
            backend.waitForResults()
          }
        ),
        (
          "disabled_in_system_settings",
          {
            backend.status = .disabledInSystemSettings
            settings.loginItem?.refresh()
            backend.waitForResults()
          }
        ),
      ])
  }

  func testSettingsPaletteAgentEmpty() throws {
    var global = SettingsLayer()
    global[SettingKeys.fontSize] = 14
    global[SettingKeys.backgroundOpacity] = 90
    global[SettingKeys.backgroundBlur] = false
    global[SettingKeys.cursorStyleBlink] = false
    let settings = SettingsPaletteModel(
      values: ScopedSettingsValues(global: global), fontNames: [], agents: [],
      localization: LocalizationStore(language: .ja),
      hasResolvedCatalog: false)
    try flow(
      "settings_palette_agent_empty", size: settingsFlowCardSize,
      render: { paletteSnapshot(settings.render, canvas: settingsFlowCardSize) },
      steps: [
        ("root", {}),
        (
          "agent_empty",
          {
            settings.render.selected = settings.rootRowIndex(for: .defaultAgent) ?? 0
            settings.render.onActivate()
          }
        ),
      ])
  }

  func testSettingsPaletteAgentCommands() throws {
    var global = SettingsLayer()
    global[SettingKeys.fontSize] = 14
    global[SettingKeys.backgroundOpacity] = 90
    global[SettingKeys.backgroundBlur] = false
    global[SettingKeys.cursorStyleBlink] = false
    global[SettingKeys.defaultAgent] = "claude"
    global[SettingKeys.agentCommandClaude] =
      "CLAUDE_CONFIG_DIR=~/.claude-work claude --dangerously-skip-permissions"
    let settings = SettingsPaletteModel(
      values: ScopedSettingsValues(global: global),
      fontNames: ["Menlo", "Monaco", "SF Mono"],
      agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja))
    let stage = NSSize(width: 500, height: 480)
    let rowIndex =
      settings.rootRows.firstIndex {
        if case .agentLaunchCommands = $0 { true } else { false }
      } ?? 0
    try flow(
      "settings_palette_agent_commands", size: stage,
      render: { paletteSnapshot(settings.render, canvas: stage) },
      steps: [
        ("root", { settings.render.selected = rowIndex }),
        ("enter", { settings.render.onActivate() }),
        ("tab_codex", { _ = settings.render.onTab() }),
        ("warning", { settings.agentLaunchCommandEditor?.currentDraft = "codex --full-auto" }),
        (
          "error_reject",
          {
            settings.agentLaunchCommandEditor?.currentDraft = "codex --model \"gpt-5"
            settings.agentLaunchCommandEditor?.confirm()
          }
        ),
        (
          "confirm_saved",
          {
            settings.agentLaunchCommandEditor?.currentDraft = "codex --no-daemon --full-auto"
            settings.agentLaunchCommandEditor?.confirm()
          }
        ),
        ("reset", { settings.agentLaunchCommandEditor?.reset() }),
        ("back_root", { settings.render.onEscape() }),
      ])
  }

}
