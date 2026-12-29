import Foundation
import os

actor SyntaxWorker {
  static let initialVisibleLines = 120
  static let quietDelay: DispatchTimeInterval = .milliseconds(250)

  private struct Mail: Sendable {
    var text: TextRope
    var version: Int
    var edits: [VersionedEdit] = []
    var visible: [ClosedRange<Int>]
    var visibleRequest = 0
    var running = false
    var quietAt: DispatchTime?
    var hurry = false
    var hasStale = false
    var timerPending = false
  }

  private let queue = DispatchSerialQueue(label: "dev.orbe.editor.syntax")
  nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
  private let mailbox: OSAllocatedUnfairLock<Mail>
  private let inbox: AnalysisInbox
  private let cancellation = SyntaxCancellation()
  private let parses = OSAllocatedUnfairLock(initialState: 0)
  private let quietDelay: DispatchTimeInterval
  private let generation: Int
  private let layers: SyntaxLayers
  private var text: TextRope
  private var version: Int
  private var roles: RoleRuns
  private var stale = IndexSet()
  private var changed = IndexSet()
  private var deposited: Int?
  private var depositedRequest = 0
  private var shownRequest = 0
  private var parsed = false

  init(
    text: TextRope, version: Int, generation: Int, rules: GrammarRules,
    registry: LanguageRegistry, inbox: AnalysisInbox, quietDelay: DispatchTimeInterval
  ) {
    self.quietDelay = quietDelay
    self.generation = generation
    layers = SyntaxLayers(rules: rules, registry: registry, cancellation: cancellation)
    self.text = text
    self.version = version
    self.inbox = inbox
    roles = RoleRuns(length: text.length)
    mailbox = OSAllocatedUnfairLock(
      initialState: Mail(
        text: text, version: version, visible: [0...(Self.initialVisibleLines - 1)], running: true))
    Task.detached(priority: .userInitiated) { [self] in await run() }
  }

  nonisolated func post(_ edit: VersionedEdit, text: TextRope) {
    let wake = mailbox.withLock { mail in
      mail.edits.append(edit)
      mail.text = text
      mail.version = edit.version
      mail.quietAt = .now() + quietDelay
      defer { mail.running = true }
      return !mail.running
    }
    if wake { start() }
  }

  nonisolated func setVisible(_ lines: [ClosedRange<Int>], request: Int) {
    wakeIfStale { mail in
      mail.visible = lines
      mail.visibleRequest = request
    }
  }

  nonisolated func boost() {
    queue.async(qos: .userInteractive, flags: .enforceQoS) {}
  }

  nonisolated func setHurry(_ hurry: Bool) {
    guard hurry else {
      mailbox.withLock { $0.hurry = false }
      return
    }
    wakeIfStale { $0.hurry = true }
  }

  nonisolated var parseCount: Int { parses.withLock { $0 } }

  nonisolated func cancel() {
    cancellation.cancel()
  }

  private nonisolated func start() {
    Task.detached(priority: .userInitiated) { [self] in await run() }
  }

  private nonisolated func wakeIfStale(_ change: @Sendable (inout Mail) -> Void) {
    let wake = mailbox.withLock { mail in
      change(&mail)
      guard !mail.running, mail.hasStale else { return false }
      mail.running = true
      return true
    }
    if wake { start() }
  }

  private nonisolated func quietElapsed() {
    wakeIfStale { $0.timerPending = false }
  }

  private func run() {
    while !cancellation.isCancelled {
      let batch = mailbox.withLock { mail -> Mail in
        defer { mail.edits = [] }
        return mail
      }
      absorb(batch)
      guard !layers.isCancelled else { return }
      shownRequest = batch.visibleRequest
      let shown = units(of: batch.visible)
      let quiet = batch.hurry || batch.quietAt.map { DispatchTime.now() >= $0 } ?? true
      if let target = nextTarget(shown: shown, quiet: quiet) {
        rebuild(target, shown: shown)
        continue
      }
      if deposited != version || depositedRequest != shownRequest { deposit(visibleReady: true) }
      let hasStale = !stale.isEmpty
      let wait = mailbox.withLock { mail -> DispatchTime?? in
        guard mail.edits.isEmpty, mail.visibleRequest == batch.visibleRequest,
          mail.hurry == batch.hurry
        else {
          return nil
        }
        mail.running = false
        mail.hasStale = hasStale
        guard hasStale, !mail.timerPending, let quietAt = mail.quietAt else { return .some(nil) }
        mail.timerPending = true
        return .some(quietAt)
      }
      guard let wait else { continue }
      if let deadline = wait {
        let wake: @Sendable () -> Void = { [weak self] in self?.quietElapsed() }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: deadline, execute: wake)
      }
      return
    }
  }

  private func absorb(_ batch: Mail) {
    text = batch.text
    guard parsed else {
      version = batch.version
      layers.parseAll(text)
      roles = RoleRuns(length: text.length)
      stale = IndexSet(integersIn: 0..<text.length)
      parsed = true
      return
    }
    guard !batch.edits.isEmpty else { return }
    for record in batch.edits {
      roles.apply(record.edit)
      stale = record.edit.track(stale)
      changed = record.edit.track(changed)
    }
    version = batch.version
    parses.withLock { $0 += 1 }
    for range in layers.apply(batch.edits, text: text).rangeView {
      let covered = self.range(of: text.rows(of: NSRange(range)))
      stale.insert(integersIn: covered.location..<NSMaxRange(covered))
    }
    stale.formUnion(layers.takeInvalidated())
  }

  private func nextTarget(shown: IndexSet, quiet: Bool) -> Range<Int>? {
    let part =
      stale.intersection(shown).rangeView.first
      ?? (quiet ? stale.rangeView.first : nil)
    guard let part else { return nil }
    let block = (part.lowerBound / SyntaxLayers.block + 1) * SyntaxLayers.block
    return part.lowerBound..<min(part.upperBound, block)
  }

  private func rebuild(_ target: Range<Int>, shown: IndexSet) {
    let spans = layers.roles(in: NSRange(target))
    guard !layers.isCancelled else { return }
    stale.formUnion(layers.takeInvalidated())
    changed.formUnion(roles.replace(NSRange(target), with: spans))
    stale.remove(integersIn: target)
    deposit(visibleReady: stale.isDisjoint(with: shown))
  }

  private func deposit(visibleReady: Bool) {
    let outcome = SyntaxOutcome(
      generation: generation, version: version, roles: roles, changed: changed,
      visibleRequest: shownRequest, visibleReady: visibleReady, complete: stale.isEmpty)
    changed = IndexSet()
    deposited = version
    depositedRequest = shownRequest
    inbox.deposit { $0.syntax.append(outcome) }
  }

  private func units(of lines: [ClosedRange<Int>]) -> IndexSet {
    var units = IndexSet()
    for range in lines.map(range(of:)) {
      units.insert(integersIn: range.location..<NSMaxRange(range))
    }
    return units
  }

  private func range(of lines: ClosedRange<Int>) -> NSRange {
    let first = min(max(0, lines.lowerBound), text.lineCount - 1)
    let last = min(max(first, lines.upperBound), text.lineCount - 1)
    let start = text.lineStart(first)
    return NSRange(location: start, length: text.lineEnd(last) - start)
  }
}

struct SyntaxOutcome: Sendable {
  let generation: Int
  let version: Int
  let roles: RoleRuns
  let changed: IndexSet
  let visibleRequest: Int
  let visibleReady: Bool
  let complete: Bool
}

struct SyntaxProgress {
  let version: Int
  let visibleRequest: Int
  let visibleReady: Bool
  let complete: Bool

  static func initial(version: Int) -> SyntaxProgress {
    SyntaxProgress(version: version, visibleRequest: 0, visibleReady: false, complete: false)
  }
}
