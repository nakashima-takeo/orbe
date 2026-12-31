import SwiftUI

indirect enum HarnessDisplayText: Equatable, Sendable {
  case raw(String)
  case key(L10nKey)
  case formatString(L10nKey, String)
  case formatKey(L10nKey, L10nKey)
  case formatCount(L10nKey, Int)
  case plural(count: Int, one: L10nKey, other: L10nKey)
  case formatGroupProgress(L10nKey, String, Int, Int)
  case formatStrings(L10nKey, [String])
  case joined(separator: String, [HarnessDisplayText])
  case adapterError(HarnessAdapterError)
  case remaining(resetsAt: Date, format: L10nKey, elapsed: HarnessDisplayText)
  case handoffReason(HarnessHandoffReasonItem)

  func resolve(with localization: LocalizationStore) -> String {
    resolve(with: localization, now: Date())
  }

  func resolve(with localization: LocalizationStore, now: Date) -> String {
    switch self {
    case .raw(let text):
      text
    case .key(let key):
      localization.string(key)
    case .formatString(let key, let value):
      localization.format(key, value)
    case .formatKey(let key, let argKey):
      localization.format(key, localization.string(argKey))
    case .formatCount(let key, let count):
      localization.format(key, count)
    case .plural(let count, let one, let other):
      localization.plural(count, one: one, other: other)
    case .formatGroupProgress(let key, let group, let done, let total):
      localization.format(key, group, done, total)
    case .formatStrings(let key, let values):
      String(format: localization.string(key), arguments: values)
    case .joined(let separator, let parts):
      parts.map { $0.resolve(with: localization, now: now) }.filter { !$0.isEmpty }.joined(
        separator: separator)
    case .adapterError(let error):
      error.localizedMessage(localization.language)
    case .remaining(let resetsAt, let format, let elapsed):
      HarnessUsagePresentation.formatResetRemaining(resetsAt: resetsAt, now: now).map {
        localization.format(format, $0)
      } ?? elapsed.resolve(with: localization, now: now)
    case .handoffReason(let reason):
      reason.text(now: now, localization: localization)
    }
  }

  var dependsOnTime: Bool {
    switch self {
    case .remaining: true
    case .joined(_, let parts): parts.contains(where: \.dependsOnTime)
    case .handoffReason(let reason): reason.resetAt != nil
    default: false
    }
  }
}

struct HarnessStreamSessionSummary: Identifiable, Equatable, Sendable {
  static let rootSessionId = "s1"

  let id: String
  let seq: Int
  let kind: HarnessAgentKind
  let parentId: String?
  let agent: String?
  let agentSource: HarnessExtensionSource?
  let model: String?
  let effort: String?
  let state: HarnessSessionState
  let recoveryWait: HarnessRecoveryWaitSnapshot?

  var isRoot: Bool { id == Self.rootSessionId }

  init(
    id: String,
    seq: Int,
    kind: HarnessAgentKind,
    parentId: String?,
    agent: String?,
    agentSource: HarnessExtensionSource?,
    model: String?,
    effort: String? = nil,
    state: HarnessSessionState,
    recoveryWait: HarnessRecoveryWaitSnapshot? = nil
  ) {
    self.id = id
    self.seq = seq
    self.kind = kind
    self.parentId = parentId
    self.agent = HarnessTextSanitizer.sanitizeOptionalTitle(agent)
    self.agentSource = agentSource
    self.model = HarnessTextSanitizer.sanitizeOptionalTitle(model)
    self.effort = effort
    self.state = state
    self.recoveryWait = recoveryWait
  }

  func rewound(to settings: HarnessRewindSettings) -> Self {
    Self(
      id: id, seq: seq, kind: settings.kind, parentId: parentId, agent: agent,
      agentSource: agentSource, model: settings.model, effort: settings.effort?.value, state: state,
      recoveryWait: recoveryWait)
  }

  init(live snapshot: HarnessSessionSnapshot) {
    self.init(
      id: snapshot.id,
      seq: snapshot.seq,
      kind: snapshot.kind,
      parentId: snapshot.parentId,
      agent: snapshot.agent,
      agentSource: snapshot.agentSource,
      model: snapshot.model,
      effort: snapshot.effort,
      state: snapshot.state,
      recoveryWait: snapshot.recoveryWait
    )
  }

  init(saved: HarnessSavedSession) {
    self.init(
      id: saved.id,
      seq: saved.seq,
      kind: saved.kind,
      parentId: saved.parentId,
      agent: saved.agent,
      agentSource: saved.agentSource,
      model: saved.model,
      effort: saved.entries.lastUsedEffort(kind: saved.kind, model: saved.model),
      state: .idle
    )
  }

  init(frozen: HarnessFrozenSession) {
    self.init(
      id: frozen.id,
      seq: frozen.seq,
      kind: frozen.kind,
      parentId: frozen.parentId,
      agent: frozen.agent,
      agentSource: frozen.agentSource,
      model: frozen.model,
      effort: frozen.entries.lastUsedEffort(kind: frozen.kind, model: frozen.model),
      state: .idle
    )
  }
}

enum HarnessStatePanelKind: Equatable {
  case dormant
  case fatal(reason: String)
  case unavailable(HarnessTabUnavailableReason)
}

struct HarnessBreadcrumbCrumb: Identifiable, Equatable {
  let id: String
  let targetSessionId: String?
  let label: HarnessDisplayText
  let disambiguationId: String?
  let modelPair: HarnessModelPairParts?
  let isCurrent: Bool

  init(
    id: String,
    targetSessionId: String?,
    label: HarnessDisplayText,
    disambiguationId: String? = nil,
    modelPair: HarnessModelPairParts?,
    isCurrent: Bool
  ) {
    self.id = id
    self.targetSessionId = targetSessionId
    self.label = label
    self.disambiguationId = disambiguationId
    self.modelPair = modelPair
    self.isCurrent = isCurrent
  }
}

struct HarnessDiffStats: Equatable, Sendable {
  let added: Int
  let removed: Int
}

struct HarnessDiffSource: Equatable, Sendable {
  let path: String
  let newText: String
}

struct HarnessStreamLogItem: Identifiable, Equatable {
  enum DotKind: Equatable {
    case chevron
    case waiting
    case done
    case idle
    case failure
    case warning
  }

  enum BodyBlock: Equatable {
    case prose(String)
    case code(String)
    case toolOutput(String)
    case diff(path: String, result: HarnessDiffResult, source: HarnessDiffSource?)
    case detailLine(HarnessDisplayText)
    case sessionLink(sessionId: String, label: HarnessDisplayText)
  }

  let id: String
  let dot: DotKind
  let verb: HarnessDisplayText
  let main: HarnessDisplayText
  let modelPair: HarnessModelPairParts?
  let diffStats: HarnessDiffStats?
  let note: HarnessDisplayText?
  let openSessionId: String?
  let fileReference: HarnessLocalPathReference?
  let isWarningEmphasis: Bool
  let body: Body

  var bodyBlocks: [BodyBlock] { body.blocks }
  var isExpandable: Bool { !bodyBlocks.isEmpty }

  func identified(by newId: String, previous: Body?) -> HarnessStreamLogItem {
    HarnessStreamLogItem(
      id: newId, dot: dot, verb: verb, main: main, modelPair: modelPair, diffStats: diffStats,
      note: note, openSessionId: openSessionId, fileReference: fileReference,
      isWarningEmphasis: isWarningEmphasis,
      body: previous?.updating(with: bodyBlocks) ?? body)
  }
}

struct HarnessTurnMetaDisplay: Equatable {
  let modelPair: HarnessModelPairParts?
  let modelOnly: String?
  let duration: String?
}

struct HarnessStreamItem: Identifiable, Equatable {
  enum Kind: Equatable {
    case userTurn(skill: String?, text: String)
    case assistantMessage(blocks: [HarnessMarkdownBlock], copySource: String?)
    case log(HarnessStreamLogItem)
    case workGroup(HarnessWorkGroup)
    case turnMeta(HarnessTurnMetaDisplay)
    case parentHandoff(HarnessParentHandoffItem)
  }

  let id: String
  let turnIndex: Int?
  let isTurnAnchor: Bool
  let kind: Kind

  static func userTurnText(skill: String?, text: String) -> String {
    [skill, text.isEmpty ? nil : text].compactMap(\.self).joined(separator: " ")
  }

  static func splitSkillTurn(_ input: String) -> (
    tag: Substring.UnicodeScalarView, body: Substring.UnicodeScalarView
  )? {
    let whitespace = CharacterSet.whitespacesAndNewlines
    let command = input.unicodeScalars.drop(while: whitespace.contains)
    guard command.first == "/" else { return nil }
    let tag = command.prefix { !whitespace.contains($0) }
    let body = command[tag.endIndex...].drop(while: whitespace.contains)
    return (tag, body)
  }
}

struct HarnessScrollRequest: Equatable {
  enum Origin: Equatable {
    case autoFollow
    case userJump
    case searchMatch
  }

  let targetId: String
  let anchor: UnitPoint
  let animated: Bool
  let origin: Origin
  let serial: UInt64

  func movesImmediatelyToBottom(reduceMotion: Bool) -> Bool {
    targetId == HarnessSessionStreamView.bottomAnchorId && (!animated || reduceMotion)
  }
}

struct HarnessLayoutSettleRequest: Equatable {
  enum Kind: Equatable {
    case expand
    case collapse
  }

  let kind: Kind
  let serial: UInt64
}

struct HarnessInquiryFocusRequest: Equatable {
  let sessionId: String
  let serial: UInt64
}

struct HarnessSessionViewState {
  var expandedOverrides: [String: Bool] = [:]
  var scrollRequest: HarnessScrollRequest?
  var layoutSettleRequest: HarnessLayoutSettleRequest?
}

struct HarnessInFlightInput: Equatable, Sendable {
  let text: String
  let precedingTurnCount: Int
}

struct HarnessDisplayedStreamID: Hashable {
  let sessionId: String
  let revision: Int
}

struct HarnessSessionStreamData {
  let id: HarnessDisplayedStreamID
  let sessionId: String
  let items: [HarnessStreamItem]
  let showsEmptyPlaceholder: Bool
  let streamingCaretItemId: String?
  let isStaticPreview: Bool
  let highlightStore: HarnessCodeHighlightStore
  let fileLinks: HarnessFileLinkContext
  let turnSpine: HarnessTurnSpineModel
  let search: HarnessStreamSearchModel
  let scrollRequest: HarnessScrollRequest?
  let layoutSettleRequest: HarnessLayoutSettleRequest?
  let isLogExpanded: (String) -> Bool
  let canAutoFollowBottom: () -> Bool
  let onToggleLog: (String) -> Void
  let onOpenSession: (String) -> Void
  let onItemVisibilityChange: (String, Bool) -> Void
  let onUserScrollStart: () -> Void
  let onBottomPinChange: (Bool) -> Void
  let onNearBottomChange: (Bool) -> Void
  let onLayoutSettled: (UInt64, Bool?) -> Void
  let onConsumeScrollRequest: (UInt64) -> Void
}

struct HarnessLiveSessionRef: Identifiable, Equatable, Sendable {
  let id: String
  let isRoot: Bool
  let agent: String?

  init(id: String, isRoot: Bool, agent: String?) {
    self.id = id
    self.isRoot = isRoot
    self.agent = agent
  }

  init(_ session: HarnessStreamSessionSummary) {
    self.id = session.id
    self.isRoot = session.isRoot
    self.agent = session.agent
  }
}

struct HarnessStreamLiveActivity: Equatable, Sendable {
  enum Mode: Equatable, Sendable {
    case hidden
    case active(
      phase: HarnessLivePhase,
      tool: HarnessLiveToolDetail?,
      thoughtExcerpt: String?,
      startedAt: Date?
    )
    case waitingChildren(children: [HarnessLiveSessionRef], startedAt: Date?)
    case backgroundWorking(sessions: [HarnessLiveSessionRef], startedAt: Date?)
  }

  let mode: Mode
  let displayedPhase: HarnessLivePhase

  static let hidden = Self(mode: .hidden, displayedPhase: .idle)

  var showsInline: Bool {
    switch mode {
    case .active, .waitingChildren: true
    case .hidden, .backgroundWorking: false
    }
  }

  var isBackgroundWorking: Bool {
    if case .backgroundWorking = mode { return true }
    return false
  }

  var isDisplayedStreaming: Bool { displayedPhase == .streaming }
}
