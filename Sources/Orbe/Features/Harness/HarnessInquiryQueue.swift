import Foundation

struct HarnessPermissionInquiry: Equatable, Sendable {
  let toolCallId: String
  let title: String
  let titleFirstLine: String
  let kind: String?
  let options: [HarnessACPPermissionOption]
  let materials: HarnessPermissionMaterials

  init(
    toolCallId: String,
    title: String,
    titleFirstLine: String? = nil,
    kind: String? = nil,
    options: [HarnessACPPermissionOption],
    materials: HarnessPermissionMaterials = HarnessPermissionMaterials()
  ) {
    self.toolCallId = toolCallId
    self.title = title
    self.titleFirstLine = titleFirstLine ?? title
    self.kind = kind
    self.options = options
    self.materials = materials
  }
}

enum HarnessInquiryKind: Equatable, Sendable {
  case permission(HarnessPermissionInquiry)
  case question(questions: [HarnessUserQuestion])
}

struct HarnessInquiry: Equatable, Sendable {
  let id: String
  let sessionId: String
  let kind: HarnessInquiryKind
  let questionNumber: String?
  let raisedAt: Date
  let draft: HarnessInquiryDraft

  @MainActor init(
    id: String = UUID().uuidString,
    sessionId: String,
    kind: HarnessInquiryKind,
    questionNumber: String? = nil,
    raisedAt: Date = Date()
  ) {
    self.id = id
    self.sessionId = sessionId
    self.kind = kind
    self.questionNumber = questionNumber
    self.raisedAt = raisedAt
    draft = HarnessInquiryDraft(kind)
  }

  var isPermission: Bool {
    if case .permission = kind { return true }
    return false
  }

  var isQuestion: Bool {
    if case .question = kind { return true }
    return false
  }
}

enum HarnessInquiryAnswer: Equatable, Sendable {
  case permission(optionId: String)
  case question(answers: [String])
}

@MainActor
final class HarnessInquiryQueue {
  enum Change: Equatable {
    case raised
    case ended(ids: [String], RequestEnding)
  }

  private enum Resolver {
    case permission(CheckedContinuation<HarnessACPPermissionOutcome, Never>)
    case question(([String]) -> Void)
  }

  struct DrainedPermission {
    let sessionId: String
    let historyTitle: String
    let optionId: String
    let continuation: CheckedContinuation<HarnessACPPermissionOutcome, Never>
  }

  private struct Entry {
    let inquiry: HarnessInquiry
    let historyTitle: String?
    let resolver: Resolver
  }

  private var entries: [Entry] = []
  private var questionSeq = 0
  var onChange: ((Change) -> Void)?

  var items: [HarnessInquiry] { entries.map(\.inquiry) }
  var head: HarnessInquiry? { entries.first?.inquiry }
  var isEmpty: Bool { entries.isEmpty }

  func restoreQuestionSequence(_ maxSeq: Int) {
    questionSeq = max(questionSeq, maxSeq)
  }

  func hasPermission(forSession sessionId: String) -> Bool {
    entries.contains { $0.inquiry.sessionId == sessionId && $0.inquiry.isPermission }
  }

  func enqueuePermission(
    sessionId: String,
    inquiry permission: HarnessPermissionInquiry,
    historyTitle: String? = nil,
    onChanged: @escaping @MainActor () -> Void
  ) async -> HarnessACPPermissionOutcome {
    let inquiry = HarnessInquiry(sessionId: sessionId, kind: .permission(permission))
    let resolvedHistoryTitle = historyTitle ?? permission.title
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if Task.isCancelled {
          continuation.resume(returning: .cancelled)
          return
        }
        entries.append(
          Entry(
            inquiry: inquiry,
            historyTitle: resolvedHistoryTitle,
            resolver: .permission(continuation)
          )
        )
        onChange?(.raised)
        onChanged()
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        if self?.withdrawPermission(id: inquiry.id, ending: .agentEnded) == true {
          onChanged()
        }
      }
    }
  }

  func enqueueQuestion(
    sessionId: String,
    questions: [HarnessUserQuestion],
    onAnswer: @escaping ([String]) -> Void
  ) -> String {
    questionSeq += 1
    let number = "q\(questionSeq)"
    let inquiry = HarnessInquiry(
      sessionId: sessionId, kind: .question(questions: questions), questionNumber: number)
    entries.append(Entry(inquiry: inquiry, historyTitle: nil, resolver: .question(onAnswer)))
    onChange?(.raised)
    return number
  }

  func answer(id: String, with answer: HarnessInquiryAnswer) throws {
    guard let index = entries.firstIndex(where: { $0.inquiry.id == id }) else {
      throw HarnessHubError.inquiryNotFound
    }
    let entry = entries[index]
    switch (entry.inquiry.kind, answer) {
    case (.permission(let permission), .permission(let optionId)):
      guard permission.options.contains(where: { $0.optionId == optionId }) else {
        throw HarnessHubError.invalidPermissionOption(optionId: optionId)
      }
      entries.remove(at: index)
      didEnd([entry], .answered)
      if case .permission(let continuation) = entry.resolver {
        continuation.resume(returning: .selected(optionId: optionId))
      }
    case (.question(let questions), .question(let answers)):
      guard answers.count == questions.count else {
        throw HarnessHubError.invalidQuestionAnswerCount(
          expected: questions.count,
          actual: answers.count
        )
      }
      entries.remove(at: index)
      didEnd([entry], .answered)
      if case .question(let callback) = entry.resolver {
        callback(answers)
      }
    default:
      throw HarnessHubError.inquiryAnswerTypeMismatch
    }
  }

  @discardableResult
  func closeAll(ending: RequestEnding) -> Bool {
    guard !entries.isEmpty else { return false }
    let removed = entries
    entries.removeAll()
    didEnd(removed, ending)
    cancelResolvers(removed)
    return true
  }

  func drainResolvablePermissions(
    excludingSessionIds: Set<String> = [],
    ending: RequestEnding,
    selectOption: ([HarnessACPPermissionOption]) -> String?
  ) -> [DrainedPermission] {
    var kept: [Entry] = []
    var removed: [Entry] = []
    var drained: [DrainedPermission] = []
    for entry in entries {
      if !excludingSessionIds.contains(entry.inquiry.sessionId),
        case .permission(let permission) = entry.inquiry.kind,
        case .permission(let continuation) = entry.resolver,
        let optionId = selectOption(permission.options)
      {
        drained.append(
          DrainedPermission(
            sessionId: entry.inquiry.sessionId,
            historyTitle: entry.historyTitle ?? permission.title,
            optionId: optionId,
            continuation: continuation
          )
        )
        removed.append(entry)
      } else {
        kept.append(entry)
      }
    }
    entries = kept
    didEnd(removed, ending)
    return drained
  }

  @discardableResult
  func close(forSessions sessionIds: Set<String>, ending: RequestEnding) -> Bool {
    guard !sessionIds.isEmpty else { return false }
    var kept: [Entry] = []
    var removed: [Entry] = []
    for entry in entries {
      if sessionIds.contains(entry.inquiry.sessionId) {
        removed.append(entry)
      } else {
        kept.append(entry)
      }
    }
    guard !removed.isEmpty else { return false }
    entries = kept
    didEnd(removed, ending)
    cancelResolvers(removed)
    return true
  }

  private func withdrawPermission(id: String, ending: RequestEnding) -> Bool {
    guard let index = entries.firstIndex(where: { $0.inquiry.id == id }) else { return false }
    let entry = entries.remove(at: index)
    didEnd([entry], ending)
    if case .permission(let continuation) = entry.resolver {
      continuation.resume(returning: .cancelled)
    }
    return true
  }

  private func didEnd(_ removed: [Entry], _ ending: RequestEnding) {
    guard !removed.isEmpty else { return }
    onChange?(.ended(ids: removed.map(\.inquiry.id), ending))
  }

  private func cancelResolvers(_ removed: [Entry]) {
    for entry in removed {
      if case .permission(let continuation) = entry.resolver {
        continuation.resume(returning: .cancelled)
      }
    }
  }
}
