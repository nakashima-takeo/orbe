import Foundation

@MainActor
@Observable
final class HarnessComposerModel {
  enum SlashTrigger {
    case tab
    case enter
    case click
  }

  enum EscapeOperation: Equatable {
    case interrupt
    case rewind
  }

  static let defaultEscapeArmDuration: TimeInterval = 1.5

  @ObservationIgnored private(set) weak var stream: HarnessStreamModel?
  @ObservationIgnored var onPersistableDraftChange: ((String?) -> Void)?
  @ObservationIgnored private var lastNotifiedPersistedDraft: String?

  private(set) var draft = "" {
    didSet {
      let submittable = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      if hasSubmittableText != submittable { hasSubmittableText = submittable }
    }
  }
  private(set) var hasSubmittableText = false
  private(set) var programmaticTextSerial: UInt64 = 0
  private(set) var programmaticDiscardUndo = false
  private(set) var isComposing = false
  private(set) var armedEscape: EscapeOperation?
  fileprivate(set) var slashCandidates: [HarnessSlashCandidate] = []
  fileprivate(set) var slashSelectedIndex = 0
  var historyIndex: Int?

  @ObservationIgnored var escapeArmDuration: TimeInterval = defaultEscapeArmDuration
  @ObservationIgnored private(set) var currentCwd = ""
  @ObservationIgnored fileprivate var canCompose = false
  @ObservationIgnored fileprivate var acceptsModelCommand = true
  @ObservationIgnored fileprivate var isComposerFocused = false
  @ObservationIgnored var historyEntries: [String] = []
  @ObservationIgnored var stashedDraft: String?
  @ObservationIgnored fileprivate var isSlashSessionActive = false
  @ObservationIgnored private(set) var isSlashPopupDisplaySuppressed = false
  @ObservationIgnored fileprivate var loadedSlashSkills: [HarnessSlashCandidate]?
  @ObservationIgnored fileprivate var dismissedSlashToken: String?
  @ObservationIgnored fileprivate var lastSlashQuery: String?
  @ObservationIgnored fileprivate var isSlashSelectionExplicit = false
  @ObservationIgnored fileprivate var slashLoadGeneration: UInt64 = 0
  @ObservationIgnored fileprivate var slashLoadTask: Task<Void, Never>?
  @ObservationIgnored private var escapeArmTask: Task<Void, Never>?

  deinit {
    slashLoadTask?.cancel()
    escapeArmTask?.cancel()
  }

  func attach(stream: HarnessStreamModel) {
    self.stream = stream
  }

  var hasSlashCandidates: Bool { !slashCandidates.isEmpty }

  var isSlashPopupOpen: Bool { hasSlashCandidates && !isSlashPopupDisplaySuppressed }

  func setSlashPopupDisplaySuppressed(_ suppressed: Bool) {
    guard isSlashPopupDisplaySuppressed != suppressed else { return }
    isSlashPopupDisplaySuppressed = suppressed
  }

  func cancelBackgroundWork() {
    disarmEscape()
    slashLoadTask?.cancel()
    slashLoadTask = nil
    slashLoadGeneration &+= 1
    isSlashSessionActive = false
    loadedSlashSkills = nil
  }

  func sync(
    cwd: String, canCompose: Bool, escapeOperation: EscapeOperation?, acceptsModelCommand: Bool
  ) {
    if currentCwd != cwd {
      currentCwd = cwd
      resetInputHistory()
      if isSlashSessionActive {
        restartSlashSkillLoad()
      }
    }
    self.canCompose = canCompose
    self.acceptsModelCommand = acceptsModelCommand
    if armedEscape != escapeOperation {
      disarmEscape()
    }
    refreshSlashState()
  }

  func setComposerFocused(_ focused: Bool) {
    guard isComposerFocused != focused else { return }
    isComposerFocused = focused
    refreshSlashState()
  }

  func updateDraftFromUser(_ newText: String) {
    draft = newText
    resetInputHistory()
    disarmEscape()
    if let dismissed = dismissedSlashToken, dismissed != newText {
      dismissedSlashToken = nil
    }
    refreshSlashState()
    notifyPersistableDraftIfNeeded()
  }

  func setComposing(_ composing: Bool) {
    guard isComposing != composing else { return }
    isComposing = composing
    refreshSlashState()
    notifyPersistableDraftIfNeeded()
  }

  func replaceDraftProgrammatically(_ newText: String, discardUndo: Bool) {
    draft = newText
    programmaticDiscardUndo = discardUndo
    programmaticTextSerial &+= 1
    if let dismissed = dismissedSlashToken, dismissed != newText {
      dismissedSlashToken = nil
    }
    refreshSlashState()
    notifyPersistableDraftIfNeeded()
  }

  static func storableDraft(_ text: String) -> String? {
    let stripped = text.replacingLiteral("\0", with: "")
    return stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : stripped
  }

  private func notifyPersistableDraftIfNeeded() {
    guard !isComposing else { return }
    flushPendingDraftForPersistence()
  }

  func flushPendingDraftForPersistence() {
    let next = Self.storableDraft(draft)
    guard next != lastNotifiedPersistedDraft else { return }
    lastNotifiedPersistedDraft = next
    onPersistableDraftChange?(next)
  }

  func loadPersistedDraft(_ text: String) {
    resetInputHistory()
    dismissedSlashToken = Self.isSlashToken(text) ? text : nil
    lastNotifiedPersistedDraft = Self.storableDraft(text)
    draft = text
    programmaticDiscardUndo = true
    programmaticTextSerial &+= 1
    refreshSlashState()
  }

  func clearAfterStashing() {
    lastNotifiedPersistedDraft = nil
    clearAfterSubmit()
  }

  func clearAfterSubmit() {
    resetInputHistory()
    dismissedSlashToken = nil
    disarmEscape()
    replaceDraftProgrammatically("", discardUndo: true)
  }

  func restoreRecoveredInput(_ recovered: String) -> Bool {
    guard !isComposing, !hasSubmittableText else { return false }
    resetInputHistory()
    replaceDraftProgrammatically(recovered, discardUndo: false)
    return true
  }

  func forceRestoreUnsentFirstInput(_ recovered: String) {
    guard draft == recovered else { return replaceDraftWithoutCompletion(recovered) }
    resetInputHistory()
    dismissedSlashToken = Self.isSlashToken(recovered) ? recovered : nil
    refreshSlashState()
  }

  func replaceDraftWithoutCompletion(_ text: String) {
    resetInputHistory()
    dismissedSlashToken = Self.isSlashToken(text) ? text : nil
    replaceDraftProgrammatically(text, discardUndo: true)
  }

  func dismissSlashPopup() {
    guard isSlashPopupOpen else { return }
    dismissedSlashToken = draft
    slashCandidates = []
    slashSelectedIndex = 0
    lastSlashQuery = nil
    isSlashSelectionExplicit = false
  }

  func moveSlashSelection(delta: Int) {
    guard isSlashPopupOpen else { return }
    let count = slashCandidates.count
    slashSelectedIndex = (slashSelectedIndex + delta % count + count) % count
    isSlashSelectionExplicit = true
  }

  func completeSlashSelection(at index: Int? = nil, via trigger: SlashTrigger) {
    let targetIndex = index ?? slashSelectedIndex
    guard slashCandidates.indices.contains(targetIndex) else { return }
    let candidate = slashCandidates[targetIndex]
    resetInputHistory()
    if candidate.kind == .command, candidate.name == HarnessSlashCandidate.modelCommandName {
      guard acceptsModelCommand else { return }
      switch trigger {
      case .tab:
        replaceDraftProgrammatically("/model ", discardUndo: false)
      case .enter, .click:
        clearAfterSubmit()
        stream?.openModelPalette()
      }
      return
    }
    replaceDraftProgrammatically("/\(candidate.name) ", discardUndo: false)
  }

  func handleMoveCommand(
    _ command: MessageTextView.KeyCommand,
    hasSelection: Bool,
    isAtFirstVisualLine: Bool
  ) -> Bool {
    guard canCompose else { return false }
    if isSlashPopupOpen {
      moveSlashSelection(delta: command == .moveUp ? -1 : 1)
      return true
    }
    guard !hasSelection else { return false }
    switch command {
    case .moveUp:
      return stepHistoryOlder(isAtFirstVisualLine: isAtFirstVisualLine)
    case .moveDown:
      return stepHistoryNewer()
    }
  }

  func handleEscape(for operation: EscapeOperation) -> Bool {
    if armedEscape == operation {
      disarmEscape()
      return true
    }
    armedEscape = operation
    escapeArmTask?.cancel()
    let duration = escapeArmDuration
    escapeArmTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(duration))
      guard !Task.isCancelled else { return }
      self?.disarmEscape()
    }
    return false
  }

  func disarmEscape() {
    escapeArmTask?.cancel()
    escapeArmTask = nil
    if armedEscape != nil { armedEscape = nil }
  }
}

extension HarnessComposerModel {
  fileprivate func refreshSlashState() {
    guard canCompose, isComposerFocused, !isComposing, historyIndex == nil, Self.isSlashToken(draft)
    else {
      endSlashSession()
      return
    }
    if dismissedSlashToken == draft {
      slashCandidates = []
      slashSelectedIndex = 0
      lastSlashQuery = nil
      isSlashSelectionExplicit = false
      return
    }
    if !isSlashSessionActive {
      isSlashSessionActive = true
      restartSlashSkillLoad()
    }
    recomputeSlashCandidates()
  }

  private func endSlashSession() {
    if isSlashSessionActive {
      isSlashSessionActive = false
      slashLoadTask?.cancel()
      slashLoadTask = nil
      slashLoadGeneration &+= 1
      loadedSlashSkills = nil
    }
    if !Self.isSlashToken(draft) { dismissedSlashToken = nil }
    lastSlashQuery = nil
    isSlashSelectionExplicit = false
    if !slashCandidates.isEmpty { slashCandidates = [] }
    if slashSelectedIndex != 0 { slashSelectedIndex = 0 }
  }

  fileprivate func restartSlashSkillLoad() {
    slashLoadGeneration &+= 1
    let generation = slashLoadGeneration
    let cwd = currentCwd
    slashLoadTask?.cancel()
    loadedSlashSkills = nil
    guard let loader = stream?.actions.loadTrustedSkills else { return }
    slashLoadTask = Task { @MainActor [weak self] in
      let skills = await loader(cwd)
      guard let self, !Task.isCancelled, self.slashLoadGeneration == generation,
        self.isSlashSessionActive
      else { return }
      self.loadedSlashSkills = skills.map { skill in
        HarnessSlashCandidate(
          name: skill.name.rawValue,
          description: HarnessTextSanitizer.sanitizeTitle(
            skill.description, limit: HarnessTextSanitizer.defaultTitleLimit),
          kind: .skill(source: skill.source, overridesUser: skill.overridesUser)
        )
      }
      self.refreshSlashState()
    }
  }

  private func recomputeSlashCandidates() {
    let query = String(draft.dropFirst()).lowercased()
    let queryChanged = lastSlashQuery != query
    lastSlashQuery = query
    if queryChanged { isSlashSelectionExplicit = false }

    let previousName: String? =
      !queryChanged && isSlashSelectionExplicit
        && slashCandidates.indices.contains(slashSelectedIndex)
      ? slashCandidates[slashSelectedIndex].name : nil

    let filtered = HarnessSlashCandidate.matching(
      query: query, includesModel: acceptsModelCommand, skills: loadedSlashSkills,
      source: loadedSlashSkills == nil ? nil : stream?.cliCommandSource)
    if slashCandidates != filtered { slashCandidates = filtered }
    slashSelectedIndex =
      previousName.flatMap { name in filtered.firstIndex { $0.name == name } } ?? 0
  }

  static func isSlashToken(_ text: String) -> Bool {
    guard text.hasPrefix("/") else { return false }
    return !text.contains(where: \.isWhitespace)
  }
}
