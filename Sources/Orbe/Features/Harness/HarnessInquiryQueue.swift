import Foundation

struct HarnessPermissionInquiry: Equatable, Sendable {
  let toolCallId: String
  let title: String
  let kind: String?
  let options: [HarnessACPPermissionOption]
  let content: [HarnessACPToolContent]
  let contentTruncated: Bool
  let rawInput: String?
  let rawInputTruncated: Bool

  init(
    toolCallId: String,
    title: String,
    kind: String? = nil,
    options: [HarnessACPPermissionOption],
    content: [HarnessACPToolContent] = [],
    contentTruncated: Bool = false,
    rawInput: String? = nil,
    rawInputTruncated: Bool = false
  ) {
    self.toolCallId = toolCallId
    self.title = title
    self.kind = kind
    self.options = options
    self.content = content
    self.contentTruncated = contentTruncated
    self.rawInput = rawInput
    self.rawInputTruncated = rawInputTruncated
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

/// 許可要求（ブロッキング RPC）と質問（ノンブロッキング同期再開）を単一 FIFO で管理する。
@MainActor
final class HarnessInquiryQueue {
  private enum Resolver {
    case permission(CheckedContinuation<HarnessACPPermissionOutcome, Never>)
    case question(([String]) -> Void)
  }

  private struct Entry {
    let inquiry: HarnessInquiry
    let resolver: Resolver
  }

  private var entries: [Entry] = []
  private var permissionSeq = 0
  private var questionSeq = 0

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
    onChanged: @escaping @MainActor () -> Void
  ) async -> HarnessACPPermissionOutcome {
    permissionSeq += 1
    let id = "p\(permissionSeq)"
    let inquiry = HarnessInquiry(
      id: id,
      sessionId: sessionId,
      kind: .permission(permission)
    )
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        // 登録直前のキャンセル競合で永久待機になるのを防ぐためボディ内で再確認する。
        if Task.isCancelled {
          continuation.resume(returning: .cancelled)
          return
        }
        entries.append(Entry(inquiry: inquiry, resolver: .permission(continuation)))
        onChanged()
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        if self?.withdrawPermission(id: id) == true {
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
    let id = "q\(questionSeq)"
    let inquiry = HarnessInquiry(
      id: id,
      sessionId: sessionId,
      kind: .question(questions: questions)
    )
    entries.append(Entry(inquiry: inquiry, resolver: .question(onAnswer)))
    return id
  }

  /// 回答の種別・選択肢 ID・問数を除去前に検証し、不正ならキューを保持したまま送出する。
  func answer(id: String, with answer: HarnessInquiryAnswer) throws {
    guard let index = entries.firstIndex(where: { $0.inquiry.id == id }) else {
      throw HarnessHubError.inquiryNotFound(id)
    }
    let entry = entries[index]
    switch (entry.inquiry.kind, answer) {
    case (.permission(let permission), .permission(let optionId)):
      guard permission.options.contains(where: { $0.optionId == optionId }) else {
        throw HarnessHubError.invalidPermissionOption(inquiryId: id, optionId: optionId)
      }
      entries.remove(at: index)
      if case .permission(let continuation) = entry.resolver {
        continuation.resume(returning: .selected(optionId: optionId))
      }
    case (.question(let questions), .question(let answers)):
      guard answers.count == questions.count else {
        throw HarnessHubError.invalidQuestionAnswerCount(
          inquiryId: id,
          expected: questions.count,
          actual: answers.count
        )
      }
      entries.remove(at: index)
      if case .question(let callback) = entry.resolver {
        callback(answers)
      }
    default:
      throw HarnessHubError.inquiryAnswerTypeMismatch(inquiryId: id)
    }
  }

  @discardableResult
  func closeAll() -> Bool {
    guard !entries.isEmpty else { return false }
    let removed = entries
    entries.removeAll()
    cancelResolvers(removed)
    return true
  }

  @discardableResult
  func close(forSessions sessionIds: Set<String>) -> Bool {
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
    cancelResolvers(removed)
    return true
  }

  private func withdrawPermission(id: String) -> Bool {
    guard let index = entries.firstIndex(where: { $0.inquiry.id == id }) else { return false }
    let entry = entries.remove(at: index)
    if case .permission(let continuation) = entry.resolver {
      continuation.resume(returning: .cancelled)
    }
    return true
  }

  private func cancelResolvers(_ removed: [Entry]) {
    for entry in removed {
      if case .permission(let continuation) = entry.resolver {
        continuation.resume(returning: .cancelled)
      }
    }
  }
}
