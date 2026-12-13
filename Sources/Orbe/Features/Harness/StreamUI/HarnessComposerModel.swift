import Foundation

/// `/` スラッシュ補完ポップアップの 1 候補。
struct HarnessSlashCandidate: Identifiable, Equatable, Sendable {
  enum Kind: Equatable, Sendable {
    case command
    case skill(source: HarnessRoleSource, overridesUser: Bool)
  }

  let name: String
  let description: String
  let kind: Kind

  var id: String { name }
}

/// ハーネス下部入力欄の独立状態モデル（下書き・`cwd` 別履歴・`/` 非同期補完・`Esc` 2 回中断アーム）。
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

  var draft = ""
  private(set) var programmaticTextSerial: UInt64 = 0
  private(set) var programmaticDiscardUndo = false
  private(set) var isComposing = false
  private(set) var isInterruptArmed = false
  fileprivate(set) var slashCandidates: [HarnessSlashCandidate] = []
  fileprivate(set) var slashSelectedIndex = 0
  fileprivate(set) var historyIndex: Int?
  /// スナップショット・プレビュー用にフォーカス条件をバイパスして `/` ポップアップを表示するフラグ。
  var forcesSlashPopupForPreview = false

  @ObservationIgnored var interruptArmDuration: TimeInterval = defaultInterruptArmDuration
  @ObservationIgnored fileprivate var currentCwd = ""
  @ObservationIgnored fileprivate var isLive = false
  @ObservationIgnored fileprivate var loadedHistoryCwd: String?
  @ObservationIgnored fileprivate var historyEntries: [String] = []
  @ObservationIgnored fileprivate var stashedDraft: String?
  @ObservationIgnored fileprivate var isSlashSessionActive = false
  @ObservationIgnored fileprivate var loadedSlashSkills: [HarnessRuntimeSkill] = []
  @ObservationIgnored fileprivate var dismissedSlashToken: String?
  @ObservationIgnored fileprivate var slashLoadGeneration: UInt64 = 0
  @ObservationIgnored fileprivate var slashLoadTask: Task<Void, Never>?
  @ObservationIgnored fileprivate var interruptArmTask: Task<Void, Never>?
  @ObservationIgnored fileprivate var usesPreviewSlashSkills = false

  deinit {
    slashLoadTask?.cancel()
    interruptArmTask?.cancel()
  }

  func attach(stream: HarnessStreamModel) {
    self.stream = stream
  }

  var isSlashPopupOpen: Bool { !slashCandidates.isEmpty }

  func cancelBackgroundWork() {
    disarmInterrupt()
    slashLoadTask?.cancel()
    slashLoadTask = nil
    slashLoadGeneration &+= 1
    isSlashSessionActive = false
  }

  func sync(cwd: String, isLive: Bool, hasRunningTurn: Bool, hasInquiries: Bool) {
    if currentCwd != cwd {
      currentCwd = cwd
      loadedHistoryCwd = nil
      historyEntries = []
      historyIndex = nil
      stashedDraft = nil
      if isSlashSessionActive, !usesPreviewSlashSkills {
        restartSlashSkillLoad()
      }
    }
    self.isLive = isLive
    if !isLive || !hasRunningTurn || hasInquiries {
      disarmInterrupt()
    }
    refreshSlashState()
  }

  /// プレビュー・テスト向けに信頼済みスキル候補を同期注入する。
  func setPreviewSlashSkills(_ skills: [HarnessRuntimeSkill]) {
    usesPreviewSlashSkills = true
    loadedSlashSkills = skills
    refreshSlashState()
  }

  func updateDraftFromUser(_ newText: String) {
    draft = newText
    historyIndex = nil
    stashedDraft = nil
    disarmInterrupt()
    if let dismissed = dismissedSlashToken, dismissed != newText {
      dismissedSlashToken = nil
    }
    refreshSlashState()
  }

  func setComposing(_ composing: Bool) {
    guard isComposing != composing else { return }
    isComposing = composing
    refreshSlashState()
  }

  func replaceDraftProgrammatically(_ newText: String, discardUndo: Bool) {
    draft = newText
    programmaticDiscardUndo = discardUndo
    programmaticTextSerial &+= 1
    if let dismissed = dismissedSlashToken, dismissed != newText {
      dismissedSlashToken = nil
    }
    refreshSlashState()
  }

  func clearAfterSubmit(submittedText: String?, cwd: String) {
    if let submittedText, loadedHistoryCwd == cwd, historyEntries.first != submittedText {
      historyEntries.insert(submittedText, at: 0)
    }
    historyIndex = nil
    stashedDraft = nil
    dismissedSlashToken = nil
    disarmInterrupt()
    replaceDraftProgrammatically("", discardUndo: true)
  }

  func restoreRecoveredInput(_ recovered: String) {
    guard !recovered.isEmpty, draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return
    }
    historyIndex = nil
    stashedDraft = nil
    replaceDraftProgrammatically(recovered, discardUndo: false)
  }

  /// `u11` スキル「入力欄へ挿入」向け前置挿入（空ならそのまま、非空かつ未付与なら前置、付与済みは維持）。
  func insertPrefix(_ prefix: String) {
    guard !prefix.isEmpty else { return }
    let next: String
    if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      next = prefix
    } else if draft.hasPrefix(prefix) {
      next = draft
    } else {
      next = prefix + draft
    }
    historyIndex = nil
    stashedDraft = nil
    disarmInterrupt()
    replaceDraftProgrammatically(next, discardUndo: false)
  }

  // MARK: - `/` 補完

  func dismissSlashPopup() {
    guard isSlashPopupOpen else { return }
    dismissedSlashToken = draft
    slashCandidates = []
    slashSelectedIndex = 0
  }

  func moveSlashSelection(delta: Int) {
    guard !slashCandidates.isEmpty else { return }
    let count = slashCandidates.count
    slashSelectedIndex = (slashSelectedIndex + delta % count + count) % count
  }

  func completeSlashSelection(at index: Int? = nil, via trigger: SlashTrigger) {
    let targetIndex = index ?? slashSelectedIndex
    guard slashCandidates.indices.contains(targetIndex) else { return }
    let candidate = slashCandidates[targetIndex]
    historyIndex = nil
    stashedDraft = nil
    if candidate.kind == .command, candidate.name == "model" {
      switch trigger {
      case .tab:
        replaceDraftProgrammatically("/model ", discardUndo: false)
      case .enter, .click:
        clearAfterSubmit(submittedText: nil, cwd: currentCwd)
        stream?.openModelPalette()
      }
      return
    }
    replaceDraftProgrammatically("/\(candidate.name) ", discardUndo: false)
  }

  // MARK: - 入力欄 `↑` / `↓`（補完選択または `cwd` 別履歴ナビゲーション）

  func handleMoveCommand(
    _ command: MessageTextView.KeyCommand,
    hasSelection: Bool,
    isAtFirstVisualLine: Bool
  ) -> Bool {
    guard isLive else { return false }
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

  // MARK: - `Esc` 2 回連打中断アーム

  /// 1 打目は 1.5 秒アームして `false`、期限内 2 打目はアームを解除して `true` を返す。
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
    ensureHistoryLoaded()
    guard !historyEntries.isEmpty else { return false }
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
    stashedDraft = nil
    replaceDraftProgrammatically(restored, discardUndo: true)
    return true
  }

  private func ensureHistoryLoaded() {
    guard loadedHistoryCwd != currentCwd else { return }
    loadedHistoryCwd = currentCwd
    historyEntries = stream?.actions.loadInputHistory(currentCwd) ?? []
  }

  fileprivate func refreshSlashState() {
    guard isLive, !isComposing, Self.isSlashToken(draft) else {
      endSlashSession()
      return
    }
    if dismissedSlashToken == draft {
      slashCandidates = []
      slashSelectedIndex = 0
      return
    }
    if !isSlashSessionActive {
      isSlashSessionActive = true
      if !usesPreviewSlashSkills {
        restartSlashSkillLoad()
      }
    }
    recomputeSlashCandidates()
  }

  private func endSlashSession() {
    if isSlashSessionActive {
      isSlashSessionActive = false
      slashLoadTask?.cancel()
      slashLoadTask = nil
      slashLoadGeneration &+= 1
      if !usesPreviewSlashSkills { loadedSlashSkills = [] }
    }
    if !Self.isSlashToken(draft) { dismissedSlashToken = nil }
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
      self.loadedSlashSkills = skills
      self.recomputeSlashCandidates()
    }
  }

  private func recomputeSlashCandidates() {
    let previousName =
      slashCandidates.indices.contains(slashSelectedIndex)
      ? slashCandidates[slashSelectedIndex].name : nil
    let query = String(draft.dropFirst()).lowercased()
    var all: [HarnessSlashCandidate] = [
      HarnessSlashCandidate(name: "model", description: "", kind: .command)
    ]
    all.append(
      contentsOf: loadedSlashSkills.map { skill in
        HarnessSlashCandidate(
          name: skill.name,
          description: skill.description,
          kind: .skill(source: skill.source, overridesUser: skill.overridesUser)
        )
      }
    )

    let filtered: [HarnessSlashCandidate]
    if query.isEmpty {
      filtered = all
    } else {
      let matching = all.filter { $0.name.lowercased().contains(query) }
      let prefix = matching.filter { $0.name.lowercased().hasPrefix(query) }
      let contains = matching.filter { !$0.name.lowercased().hasPrefix(query) }
      filtered = prefix + contains
    }
    slashCandidates = filtered
    if let previousName, let idx = filtered.firstIndex(where: { $0.name == previousName }) {
      slashSelectedIndex = idx
    } else {
      slashSelectedIndex = 0
    }
  }

  static func isSlashToken(_ text: String) -> Bool {
    guard text.hasPrefix("/") else { return false }
    return !text.contains(where: \.isWhitespace)
  }
}
