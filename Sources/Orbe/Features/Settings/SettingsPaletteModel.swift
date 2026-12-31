import OrbeSound
import SwiftUI

@Observable final class SettingsPaletteModel {
  var onApply: (SettingChange, SettingsScope) -> Void = { _, _ in }
  var onDismiss: () -> Void = {}
  var onSelectLanguage: (Language) -> Void = { _ in }
  var onOpenAccessibilitySettings: () -> Void = {}
  var onPreviewSound: ((ResolvedSource?, AgentSoundEvent, Int) -> Void)?
  var pickSoundFile: (() -> URL?)?
  var importSoundFile: ((URL) -> Result<CustomSoundSource, SoundFileImporter.ImportError>)?

  let localization: LocalizationStore

  enum Mode {
    case root, font, tabTitleFont, emojiFont, theme, agent, harnessApprovalPolicy,
      agentLaunchCommands, agentStates, agentIcon(AgentStateIcon.Kind), worktreeDirPresets,
      worktreeDirCustom, language, update, notificationSound, notificationSoundCustom, subpalette
  }

  enum RootRow {
    case scope
    case sectionHeader(RootSection)
    case setting(SettingDescriptor)
    case agentLaunchCommands
    case subpalette(SettingsSubpaletteEntry)
    case language
    case update
    case loginItem
    case cmdTapPermission
  }

  let rootOrder = SettingsRegistry.rootOrder
  var visibleRootRows: [RootRow] = []

  let render = PaletteModel()
  private(set) var mode: Mode = .root
  var rootRowBeforeDrill: RootRowIdentity = .setting(.fontSize)
  var stateRowBeforeDrill = 0

  let workspaceId: UUID

  @ObservationIgnored let harnessSession: HarnessSettingsSession?
  let harnessEntries: [SettingsSubpaletteEntry]
  let remoteAccessEntry: SettingsSubpaletteEntry?
  @ObservationIgnored var activeSubpalette: (any SettingsSubpaletteController)?
  @ObservationIgnored lazy var subpaletteHost: SettingsSubpaletteHost = MainActor.assumeIsolated {
    SettingsSubpaletteHost(owner: self, localization: localization)
  }

  var currentRowIndex: Int?

  var previewEvent: AgentSoundEvent = .done

  enum PreviewTarget: Equatable {
    case rootSetting(SettingID)
    case notificationSound(row: Int)
    case soundCustom(SoundCustomRow)
  }

  struct PreviewIndicator {
    var target: PreviewTarget
    var event: AgentSoundEvent
  }

  var previewIndicator: PreviewIndicator?
  var previewGeneration = 0
  var schedulePreviewEnd: (TimeInterval, @escaping () -> Void) -> Void = { delay, fire in
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: fire)
  }

  var worktreeDirError: String?

  var customSoundError: String?

  var agentLaunchCommandEditor: AgentLaunchCommandEditorModel?

  var values: ScopedSettingsValues
  let update: UpdateState?
  @ObservationIgnored let loginItem: LoginItem?
  let fontNames: [String]
  let allFontNames: [String]
  var detectedAgents: [String]
  var hasResolvedCatalog: Bool
  let cmdTapPermissionGranted: (() -> Bool)?
  static let themeModes: [ThemeMode] = [.auto, .dark, .light]
  static let emojiFontModes: [EmojiFontMode] = [.noto, .apple]
  var fontRows: [String] = []
  var fontDefaultRowVisible = false

  var guiAgentState: AgentLaunchResolution {
    AgentLauncher.resolveGUIState(
      detected: detectedAgents.map { AgentCLI(command: $0, path: $0) },
      settings: values.effective,
      hasResolvedCatalog: hasResolvedCatalog
    )
  }

  var agents: [String] {
    guiAgentState.options.map(\.command)
  }

  var resolvedAgent: String? {
    guiAgentState.defaultCommand
  }

  init(
    values: ScopedSettingsValues, fontNames: [String], allFontNames: [String] = [],
    agents: [String], localization: LocalizationStore, update: UpdateState? = nil,
    loginItem: LoginItem? = nil, remoteAccess: RemoteAccessSettings? = nil,
    cmdTapPermissionGranted: (() -> Bool)? = nil, hasResolvedCatalog: Bool = true,
    harnessContext: HarnessSettingsContext? = nil,
    harnessEntries: [SettingsSubpaletteEntry]? = nil,
    workspaceId: UUID? = nil
  ) {
    self.workspaceId = workspaceId ?? harnessContext?.workspaceId ?? UUID()
    self.values = values
    self.update = update
    self.loginItem = loginItem
    self.fontNames = fontNames
    self.allFontNames = allFontNames
    self.detectedAgents = agents
    self.hasResolvedCatalog = hasResolvedCatalog
    self.localization = localization
    self.cmdTapPermissionGranted = cmdTapPermissionGranted
    let session = harnessContext.map { ctx in MainActor.assumeIsolated { ctx.makeSession() } }
    self.harnessSession = session
    self.harnessEntries =
      harnessEntries ?? session.map { s in MainActor.assumeIsolated { s.entries } } ?? []
    remoteAccessEntry = remoteAccess.map(RemoteAccessSubpaletteController.entry)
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
    render.onOptionUp = { [weak self] in self?.optionArrow(up: true) ?? false }
    render.onOptionDown = { [weak self] in self?.optionArrow(up: false) ?? false }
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
    bindHarnessExtensionSummary()
    bindLoginItem()
    rebuild()
    render.place(rootRowIndex(for: .setting(.fontSize)) ?? 0)
    render.clampSelection()
  }

  var isNotificationSoundMode: Bool {
    if case .notificationSound = mode { return true }
    return false
  }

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

  func focus() { render.focus() }

  func assign(_ change: SettingChange) { assign(change, scope: values.scope) }

  func setMode(_ m: Mode, select: Int? = nil, prefill: String = "") {
    if case .subpalette = mode {
      if case .subpalette = m {
      } else {
        leaveActiveSubpalette()
      }
    }
    render.clearScrollEdgeRequest()
    if case .notificationSound = m { previewEvent = .done }
    cancelPreviewIndicator()
    mode = m
    render.query = prefill
    rebuild()
    render.place(select ?? currentRowIndex ?? 0)
    render.clampSelection()
    focus()
  }

  func rebuild() {
    currentRowIndex = nil
    render.segments = []
    render.caption = ""
    render.customBody = nil
    render.customBodyFocusesCard = false
    render.headerPills = []
    render.breadcrumbContent = nil
    render.rightArrowNeedsCaretAtEnd = false
    switch mode {
    case .root: rebuildRoot()
    case .font: rebuildFont()
    case .tabTitleFont: rebuildTabTitleFont()
    case .emojiFont: rebuildEmojiFont()
    case .theme: rebuildTheme()
    case .agent: rebuildAgent()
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
    syncPreviewAccessory()
    render.clampSelection()
  }
}
