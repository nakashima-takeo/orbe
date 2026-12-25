import Foundation
import os

public enum AnalysisRequest: Equatable, Sendable {
  case find(String)
  case selectionOccurrences(
    SearchQuestion, selections: [NSRange], findNeedle: String?, findFieldFocused: Bool)
  case wordOccurrences(NSRange)

  public enum Kind: Hashable, Sendable {
    case find
    case selectionOccurrences
    case wordOccurrences
  }

  public var kind: Kind {
    switch self {
    case .find: .find
    case .selectionOccurrences: .selectionOccurrences
    case .wordOccurrences: .wordOccurrences
    }
  }
}

final class AnalysisInbox: Sendable {
  struct Contents: Sendable {
    var syntax: [SyntaxOutcome] = []
    var comparison: ComparisonOutcome?
    var hunks: HunksOutcome?
    var ranges: [AnalysisRequest.Kind: RangesOutcome] = [:]
  }

  private struct State: Sendable {
    var contents = Contents()
    var wake: (@MainActor @Sendable () -> Void)?
    var wakeScheduled = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let arrived = DispatchSemaphore(value: 0)

  func setWake(_ wake: @escaping @MainActor @Sendable () -> Void) {
    state.withLock { $0.wake = wake }
  }

  func deposit(_ put: @Sendable (inout Contents) -> Void) {
    let wake = state.withLock { state -> (@MainActor @Sendable () -> Void)? in
      put(&state.contents)
      guard !state.wakeScheduled, let wake = state.wake else { return nil }
      state.wakeScheduled = true
      return wake
    }
    arrived.signal()
    if let wake { DispatchQueue.main.async { MainActor.assumeIsolated { wake() } } }
  }

  func take() -> Contents {
    state.withLock { state in
      defer {
        state.contents = Contents()
        state.wakeScheduled = false
      }
      return state.contents
    }
  }

  func wait(until deadline: DispatchTime) -> Bool {
    arrived.wait(timeout: deadline) == .success
  }
}

struct ComparisonOutcome: Sendable {
  let version: Int
  let same: Bool
}

struct HunksOutcome: Sendable {
  let version: Int
  let generation: Int
  let comparison: LineComparison
}

struct RangesOutcome: Sendable {
  let version: Int
  let request: AnalysisRequest
  let ranges: [NSRange]
}

actor DocumentAnalysis {
  private enum Work: Sendable {
    case comparison(synced: TextRope)
    case hunks(baseline: String, purpose: LineComparison.Purpose, generation: Int)
    case ranges(AnalysisRequest)
  }

  private struct Job: Sendable {
    let text: TextRope
    let version: Int
    let work: Work
  }

  private struct Mail: Sendable {
    var comparison: Job?
    var hunks: Job?
    var ranges: [AnalysisRequest.Kind: Job] = [:]
    var running = false

    mutating func next() -> Job? {
      if let job = comparison {
        comparison = nil
        return job
      }
      for kind in [AnalysisRequest.Kind.wordOccurrences, .selectionOccurrences, .find] {
        if let job = ranges.removeValue(forKey: kind) { return job }
      }
      defer { hunks = nil }
      return hunks
    }
  }

  private let queue = DispatchSerialQueue(label: "dev.orbe.editor.analysis")
  nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
  private let mailbox = OSAllocatedUnfairLock(initialState: Mail())
  private let inbox: AnalysisInbox

  init(inbox: AnalysisInbox) {
    self.inbox = inbox
  }

  nonisolated func postComparison(text: TextRope, version: Int, synced: TextRope) {
    post { $0.comparison = Job(text: text, version: version, work: .comparison(synced: synced)) }
  }

  nonisolated func postHunks(
    text: TextRope, version: Int, baseline: String, purpose: LineComparison.Purpose,
    generation: Int
  ) {
    post {
      $0.hunks = Job(
        text: text, version: version,
        work: .hunks(baseline: baseline, purpose: purpose, generation: generation))
    }
  }

  nonisolated func post(_ request: AnalysisRequest, text: TextRope, version: Int) {
    post { $0.ranges[request.kind] = Job(text: text, version: version, work: .ranges(request)) }
  }

  private nonisolated func post(_ put: @Sendable (inout Mail) -> Void) {
    let wake = mailbox.withLock { mail in
      put(&mail)
      defer { mail.running = true }
      return !mail.running
    }
    if wake { Task.detached(priority: .userInitiated) { [self] in await run() } }
  }

  private func run() {
    while let job = mailbox.withLock({ mail -> Job? in
      guard let job = mail.next() else {
        mail.running = false
        return nil
      }
      return job
    }) {
      switch job.work {
      case .comparison(let synced):
        let outcome = ComparisonOutcome(
          version: job.version, same: job.text.hasSameContent(as: synced))
        inbox.deposit { $0.comparison = outcome }
      case .hunks(let baseline, let purpose, let generation):
        let outcome = HunksOutcome(
          version: job.version, generation: generation,
          comparison: LineComparison(base: baseline, current: job.text, for: purpose))
        inbox.deposit { $0.hunks = outcome }
      case .ranges(let request):
        let outcome = RangesOutcome(
          version: job.version, request: request, ranges: ranges(of: request, in: job.text)
        )
        inbox.deposit { $0.ranges[request.kind] = outcome }
      }
    }
  }

  private func ranges(of request: AnalysisRequest, in text: TextRope) -> [NSRange] {
    switch request {
    case .find(let needle):
      TextSearch.matches(of: needle, in: text)
    case .selectionOccurrences(let question, let selections, let findNeedle, let findFieldFocused):
      Occurrences.selectionOccurrences(
        of: question, selections: selections, in: text, findNeedle: findNeedle,
        findFieldFocused: findFieldFocused)
    case .wordOccurrences(let word):
      Occurrences.wordOccurrences(of: word, in: text)
    }
  }
}
