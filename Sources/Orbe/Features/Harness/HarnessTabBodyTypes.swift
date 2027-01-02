import Foundation

extension HarnessTabBody {
  enum DraftField {
    case stash
    case composer
  }

  enum Change {
    case bodyChanged
    case hubEvent(HarnessHubEvent)
    case draftLoaded(String?)
    case firstInputResent(HarnessHumanInput)
    case rewindChanged
  }

  var isDormant: Bool {
    if case .dormant = binding { return true }
    return false
  }

  func closureTitle(explicitTitle: String?) -> String? {
    HarnessTextSanitizer.sanitizeOptionalTitle(explicitTitle)
      ?? HarnessTextSanitizer.sanitizeOptionalTitle(conversationTitle)
  }

  var latestRootKind: HarnessAgentKind? {
    if let connectingTarget { return connectingTarget.kind }
    return switch binding {
    case .fresh(let draft, _, _): draft.kind
    case .saved(let saved, _), .awaitingJob(let saved): saved.sessions.first?.kind ?? rootKind
    case .live(let hub): MainActor.assumeIsolated { hub.sessionList.first?.kind } ?? rootKind
    case .failed(_, let snapshot): snapshot?.sessions.first?.kind ?? rootKind
    case .dormant, .unavailable: rootKind
    }
  }
}

enum HarnessTabUnavailableReason: Equatable {
  case databaseUnavailable(String)
  case corruptConversation
  case loadFailed(String)

  func detail(_ localization: LocalizationStore) -> String {
    switch self {
    case .databaseUnavailable(let reason):
      Self.combined(localization.string(.harnessStateDbUnavailableDetail), reason: reason)
    case .corruptConversation:
      localization.string(.harnessStateCorruptDetail)
    case .loadFailed(let reason):
      Self.combined(localization.string(.harnessStateLoadFailedDetail), reason: reason)
    }
  }

  private static func combined(_ guidance: String, reason: String) -> String {
    let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? guidance : "\(guidance)\n\(trimmed)"
  }
}

struct HarnessDraftConfig: Equatable, Sendable {
  private(set) var kind: HarnessAgentKind?
  private(set) var model: String?
  private(set) var selectionIsFixed: Bool
  private(set) var retryLimit: HarnessAgyManualRetry.Limit?
  private(set) var effort: HarnessEffortChoice?
  private(set) var approvalPolicy: HarnessApprovalPolicy
  private(set) var approvalPolicyIsExplicit: Bool

  init(
    kind: HarnessAgentKind? = nil,
    model: String? = nil,
    selectionIsFixed: Bool = false,
    approvalPolicy: HarnessApprovalPolicy = .auto,
    approvalPolicyIsExplicit: Bool = false
  ) {
    self.kind = kind
    self.model = kind != nil ? Self.normalized(model) : nil
    self.selectionIsFixed = kind != nil && selectionIsFixed
    self.approvalPolicy = approvalPolicy
    self.approvalPolicyIsExplicit = approvalPolicyIsExplicit
  }

  mutating func select(
    kind nextKind: HarnessAgentKind, model nextModel: String?,
    retryLimit: HarnessAgyManualRetry.Limit? = nil
  ) {
    self.retryLimit = retryLimit
    kind = nextKind
    model = Self.normalized(nextModel)
    selectionIsFixed = true
    effort = nil
  }

  mutating func selectEffort(_ choice: HarnessEffortChoice) {
    effort = choice
  }

  mutating func fixSelection() {
    selectionIsFixed = kind != nil
  }

  mutating func selectApprovalPolicy(_ policy: HarnessApprovalPolicy) {
    approvalPolicy = policy
    approvalPolicyIsExplicit = true
  }

  @discardableResult
  mutating func reselect(from initial: HarnessDraftConfig) -> Bool {
    guard !selectionIsFixed else { return false }
    return adoptSelection(of: initial)
  }

  @discardableResult
  mutating func adoptSelection(of initial: HarnessDraftConfig) -> Bool {
    let kindChanged = kind != initial.kind
    kind = initial.kind
    model = initial.model
    selectionIsFixed = initial.selectionIsFixed
    retryLimit = initial.retryLimit
    return kindChanged
  }

  @discardableResult
  mutating func fillUnresolvedKind(from initial: HarnessDraftConfig) -> Bool {
    kind == nil && reselect(from: initial)
  }

  mutating func applyImplicitApprovalPolicy(_ policy: HarnessApprovalPolicy) {
    guard !approvalPolicyIsExplicit else { return }
    approvalPolicy = policy
  }

  private static func normalized(_ model: String?) -> String? {
    guard let trimmed = model?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
    else { return nil }
    return trimmed
  }
}

struct HarnessConnectTarget: Equatable, Sendable {
  let kind: HarnessAgentKind
  let model: String?
}

struct HarnessDraftEnvironment: Equatable, Sendable {
  let adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus]

  static let empty = Self(adapterStatuses: [:])
}

enum HarnessConnectFailure: Equatable, Sendable {
  case adapterNotInstalled(HarnessAgentKind?)
  case adapterSetupRequired(HarnessAdapterError)
  case allFallbackCandidatesUnavailable(earliestRecoveryAt: Date?, hasAdapterProblemOnly: Bool)
  case folderMissing(String)
  case repositoryUntrusted(HarnessRepositoryTarget)
  case other(String)

  var focusKind: HarnessAgentKind? {
    switch self {
    case .adapterNotInstalled(let kind): kind
    case .adapterSetupRequired(let error): error.focusKind
    case .allFallbackCandidatesUnavailable, .folderMissing, .repositoryUntrusted, .other: nil
    }
  }

  var adapterError: HarnessAdapterError? {
    switch self {
    case .adapterNotInstalled(let kind):
      kind.map(HarnessAdapterError.adapterNotInstalled) ?? .noAdapterInstalled
    case .adapterSetupRequired(let error):
      error
    case .allFallbackCandidatesUnavailable, .folderMissing, .repositoryUntrusted, .other:
      nil
    }
  }

  func localizedMessage(_ language: Language) -> String {
    if let adapterError { return adapterError.localizedMessage(language) }
    switch self {
    case .allFallbackCandidatesUnavailable(_, let hasAdapterProblemOnly):
      return L10n.string(
        hasAdapterProblemOnly ? .harnessBannerFallbackAdapterOnly : .harnessBannerFallbackExhausted,
        language)
    case .folderMissing(let folder):
      return HarnessHubError.folderMissing(folder).localizedDescription
    case .repositoryUntrusted(let target):
      return HarnessHubError.repositoryUntrusted(target).localizedDescription
    case .other(let message):
      return message
    case .adapterNotInstalled, .adapterSetupRequired:
      return ""
    }
  }

  static func allFallbackCandidatesUnavailable(_ resolution: HarnessChainResolution) -> Self {
    .allFallbackCandidatesUnavailable(
      earliestRecoveryAt: resolution.earliestRecoveryAt,
      hasAdapterProblemOnly: resolution.hasAdapterProblemOnly)
  }

  var localizedMessage: String { localizedMessage(.ja) }

  static func from(_ error: Error) -> Self {
    if let adapterError = error as? HarnessAdapterError {
      switch adapterError {
      case .adapterNotInstalled(let kind):
        return .adapterNotInstalled(kind)
      case .noAdapterInstalled:
        return .adapterNotInstalled(nil)
      case .invalidCustomCommand, .corruptManagedAdapter, .missingNodeRuntime, .unsafeManagedPath:
        return .adapterSetupRequired(adapterError)
      default:
        break
      }
    }
    switch error {
    case HarnessHubError.folderMissing(let folder): return .folderMissing(folder)
    case HarnessHubError.repositoryUntrusted(let target): return .repositoryUntrusted(target)
    default: break
    }
    let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    return .other(
      HarnessTextSanitizer.sanitizeErrorMessage(detail, fallback: "接続に失敗しました。"))
  }
}

enum HarnessTabBinding {
  case dormant
  case saved(HarnessSavedConversation, failure: HarnessConnectFailure? = nil)
  case awaitingJob(HarnessSavedConversation)
  case fresh(
    draft: HarnessDraftConfig = HarnessDraftConfig(),
    environment: HarnessDraftEnvironment = .empty,
    failure: HarnessConnectFailure? = nil
  )
  case live(HarnessHub)
  case failed(String, snapshot: HarnessConversationSnapshot? = nil)
  case unavailable(HarnessTabUnavailableReason)
}

struct HarnessConversationSnapshot: Equatable, Sendable {
  let cwd: String
  let approvalPolicy: HarnessApprovalPolicy
  let sessions: [HarnessFrozenSession]

  init(
    cwd: String,
    approvalPolicy: HarnessApprovalPolicy = .auto,
    sessions: [HarnessFrozenSession]
  ) {
    self.cwd = cwd
    self.approvalPolicy = approvalPolicy
    self.sessions = sessions
  }
}

struct HarnessFrozenSession: Equatable, Sendable {
  let id: String
  let seq: Int
  let kind: HarnessAgentKind
  let parentId: String?
  let agent: String?
  let agentSource: HarnessExtensionSource?
  let model: String?
  let entries: [HarnessEntry]
}
