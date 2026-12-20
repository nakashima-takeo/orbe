import Foundation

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

  private(set) var draft = "" {
    didSet {
      let submittable = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      if hasSubmittableText != submittable { hasSubmittableText = submittable }
    }
  }
  /// 送信できる文字を含むか（`draft` から導く粗い真偽）。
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
  @ObservationIgnored fileprivate var isComposerFocused = false
  @ObservationIgnored fileprivate var historyEntries: [String] = []
  @ObservationIgnored fileprivate var stashedDraft: String?
  @ObservationIgnored fileprivate var isSlashSessionActive = false
  /// 余白不足で `/` 補完を描いていないか（画面ルートが書き込み、キー操作の判定だけが読む）。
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

  /// `/` 補完の候補があるか（描画とアンカー記録の判定）。
  var hasSlashCandidates: Bool { !slashCandidates.isEmpty }

  /// `/` 補完が画面に出ていてキー操作（Enter・↑↓・Tab・Esc）を受けるか。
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

  func clearAfterSubmit() {
    historyIndex = nil
    historyEntries = []
    stashedDraft = nil
    dismissedSlashToken = nil
    disarmInterrupt()
    replaceDraftProgrammatically("", discardUndo: true)
  }

  func restoreRecoveredInput(_ recovered: String) {
    guard !recovered.isEmpty, !isComposing,
      draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      return
    }
    historyIndex = nil
    historyEntries = []
    stashedDraft = nil
    replaceDraftProgrammatically(recovered, discardUndo: false)
  }

  /// 接続の失敗・中断で戻った未送信の初回入力を、入力中の内容に関わらず入力欄へ戻す。
  /// 同じ文が残っていればキャレットと取り消し履歴を保ち、`/` 1 語の復元では補完を開かない。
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
    historyEntries = []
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

  // MARK: - 入力欄 `↑` / `↓`（補完選択または `cwd` 別履歴ナビゲーション）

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

    var all: [HarnessSlashCandidate] = [
      HarnessSlashCandidate(name: "model", description: "", kind: .command)
    ]
    all.append(contentsOf: loadedSlashSkills)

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
