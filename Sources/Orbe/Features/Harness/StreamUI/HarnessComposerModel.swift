import Foundation

@MainActor
@Observable
final class HarnessComposerModel {
  enum SlashTrigger {
    case tab
    case enter
    case click
  }

  static let defaultInterruptArmDuration: TimeInterval = 1.5

  @ObservationIgnored fileprivate weak var stream: HarnessStreamModel?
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
  private(set) var isInterruptArmed = false
  fileprivate(set) var slashCandidates: [HarnessSlashCandidate] = []
  fileprivate(set) var slashSelectedIndex = 0
  fileprivate(set) var historyIndex: Int?

  @ObservationIgnored var interruptArmDuration: TimeInterval = defaultInterruptArmDuration
  @ObservationIgnored fileprivate var currentCwd = ""
  @ObservationIgnored fileprivate var canCompose = false
  @ObservationIgnored fileprivate var hasInquiries = false
  @ObservationIgnored fileprivate var isComposerFocused = false
  @ObservationIgnored fileprivate var historyEntries: [String] = []
  @ObservationIgnored fileprivate var stashedDraft: String?
  @ObservationIgnored fileprivate var isSlashSessionActive = false
  @ObservationIgnored private(set) var isSlashPopupDisplaySuppressed = false
  @ObservationIgnored fileprivate var loadedSlashSkills: [HarnessSlashCandidate] = []
  @ObservationIgnored fileprivate var dismissedSlashToken: String?
  @ObservationIgnored fileprivate var lastSlashQuery: String?
  @ObservationIgnored fileprivate var isSlashSelectionExplicit = false
  @ObservationIgnored fileprivate var slashLoadGeneration: UInt64 = 0
  @ObservationIgnored fileprivate var slashLoadTask: Task<Void, Never>?
  @ObservationIgnored fileprivate var interruptArmTask: Task<Void, Never>?

  deinit {
    slashLoadTask?.cancel()
    interruptArmTask?.cancel()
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
    disarmInterrupt()
    slashLoadTask?.cancel()
    slashLoadTask = nil
    slashLoadGeneration &+= 1
    isSlashSessionActive = false
    loadedSlashSkills = []
  }

  func sync(cwd: String, canCompose: Bool, canInterrupt: Bool, hasInquiries: Bool) {
    if currentCwd != cwd {
      currentCwd = cwd
      historyEntries = []
      historyIndex = nil
      stashedDraft = nil
      if isSlashSessionActive {
        restartSlashSkillLoad()
      }
    }
    self.canCompose = canCompose
    self.hasInquiries = hasInquiries
    if !canInterrupt || hasInquiries {
      disarmInterrupt()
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
    historyIndex = nil
    historyEntries = []
    stashedDraft = nil
    disarmInterrupt()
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

  @discardableResult
  func flushPendingDraftForPersistence() -> String? {
    let next = Self.storableDraft(draft)
    if next != lastNotifiedPersistedDraft {
      lastNotifiedPersistedDraft = next
      onPersistableDraftChange?(next)
    }
    return next
  }

  func loadPersistedDraft(_ text: String) {
    historyIndex = nil
    historyEntries = []
    stashedDraft = nil
    dismissedSlashToken = Self.isSlashToken(text) ? text : nil
    lastNotifiedPersistedDraft = Self.storableDraft(text)
    draft = text
    programmaticDiscardUndo = true
    programmaticTextSerial &+= 1
    refreshSlashState()
  }

  func clearAfterSubmit() {
    historyIndex = nil
    historyEntries = []
    stashedDraft = nil
    dismissedSlashToken = nil
    disarmInterrupt()
    replaceDraftProgrammatically("", discardUndo: true)
  }

  func restoreRecoveredInput(_ recovered: String) -> Bool {
    guard !isComposing, !hasSubmittableText else { return false }
    historyIndex = nil
    historyEntries = []
    stashedDraft = nil
    replaceDraftProgrammatically(recovered, discardUndo: false)
    return true
  }

  func forceRestoreUnsentFirstInput(_ recovered: String) {
    historyIndex = nil
    historyEntries = []
    stashedDraft = nil
    dismissedSlashToken = Self.isSlashToken(recovered) ? recovered : nil
    if draft == recovered {
      refreshSlashState()
    } else {
      replaceDraftProgrammatically(recovered, discardUndo: true)
    }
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
    historyIndex = nil
    historyEntries = []
    stashedDraft = nil
    if candidate.kind == .command, candidate.name == "model" {
      guard !hasInquiries else { return }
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

  func handleInterruptEscape() -> Bool {
    if isInterruptArmed {
      disarmInterrupt()
      return true
    }
    isInterruptArmed = true
    interruptArmTask?.cancel()
    let duration = interruptArmDuration
    interruptArmTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(duration))
      guard !Task.isCancelled else { return }
      self?.disarmInterrupt()
    }
    return false
  }

  func disarmInterrupt() {
    interruptArmTask?.cancel()
    interruptArmTask = nil
    if isInterruptArmed { isInterruptArmed = false }
  }
}

extension HarnessComposerModel {
  fileprivate func stepHistoryOlder(isAtFirstVisualLine: Bool) -> Bool {
    if let current = historyIndex {
      let next = min(current + 1, historyEntries.count - 1)
      if next != current, historyEntries.indices.contains(next) {
        historyIndex = next
        replaceDraftProgrammatically(historyEntries[next], discardUndo: true)
      }
      return true
    }
    guard isAtFirstVisualLine else { return false }
    let loaded = stream?.actions.loadInputHistory(currentCwd) ?? []
    guard !loaded.isEmpty else { return false }
    historyEntries = loaded
    stashedDraft = draft
    historyIndex = 0
    replaceDraftProgrammatically(historyEntries[0], discardUndo: true)
    return true
  }

  fileprivate func stepHistoryNewer() -> Bool {
    guard let current = historyIndex else { return false }
    if current > 0 {
      let next = current - 1
      historyIndex = next
      replaceDraftProgrammatically(historyEntries[next], discardUndo: true)
      return true
    }
    let restored = stashedDraft ?? ""
    historyIndex = nil
    historyEntries = []
    stashedDraft = nil
    replaceDraftProgrammatically(restored, discardUndo: true)
    return true
  }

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
      loadedSlashSkills = []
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
    loadedSlashSkills = []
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

    let modelCommand =
      hasInquiries ? [] : [HarnessSlashCandidate(name: "model", description: "", kind: .command)]
    let all = modelCommand + loadedSlashSkills
    let filtered =
      query.isEmpty
      ? all
      : {
        let matching = all.filter { $0.name.lowercased().contains(query) }
        return matching.filter { $0.name.lowercased().hasPrefix(query) }
          + matching.filter { !$0.name.lowercased().hasPrefix(query) }
      }()
    slashCandidates = filtered
    slashSelectedIndex =
      previousName.flatMap { name in filtered.firstIndex { $0.name == name } } ?? 0
  }

  static func isSlashToken(_ text: String) -> Bool {
    guard text.hasPrefix("/") else { return false }
    return !text.contains(where: \.isWhitespace)
  }
}
