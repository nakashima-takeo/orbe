import Foundation
import os

/// 文書 1 つの構文の裏の仕事。構文の層（`SyntaxLayers`）を状態に持ち、本文の写しから文書全体の役割の並びを作って受け取り箱
/// へ置く。専用の直列キューを executor にする——構文木は actor の中だけにあり、main からの参照はコンパイラが拒む。
///
/// 文書は編集ごとに、編集（行と桁つき）と最新の写しを郵便受けに積み、止まっていれば起こす。起きた裏の仕事は、郵便受けの
/// 編集をまとめて受け取って全部当ててから 1 回だけ差分解析し（速い打鍵は 1 回に畳まれる）、「構文木が変わった区間 ∪
/// 編集の区間」に掛かる行を丸ごと「まだ作り直していない」に足す——字の中身で役割が決まる capture（`#match?` など）は、
/// 構文木が変わらなくても役割が変わるから。作り直しは格子で切った区間ずつ、見えている範囲を先に進め、区切りごとに役割の並びの写しと役割が
/// 変わった字を版つきで置く。見えていない範囲は、最後の編集から `quietDelay` 経つまで始めない（打鍵が続く間は見えている範囲
/// だけを作る。開いてから編集が無ければ待たない）。区切りの間に新しい編集が来ていれば、それを先に当てる。文書を閉じたら、走っている解析を打ち切って止まる。
actor SyntaxWorker {
  /// 見えている範囲を知らせる前（面を初めて見せる前）に先に作る行の数（高い画面の 1 画面ぶん）。
  static let initialVisibleLines = 120
  /// 最後の編集から、見えていない範囲の作り直しを始めるまでの待ち（既定）。
  static let quietDelay: DispatchTimeInterval = .milliseconds(250)

  private struct Mail: Sendable {
    var text: TextRope
    var version: Int
    var edits: [VersionedEdit] = []
    /// 見えている行の区間の配列（最新の版の行）と、それを渡した依頼の番号。
    var visible: [ClosedRange<Int>]
    var visibleRequest = 0
    var running = false
    /// 見えていない範囲の作り直しを始めてよくなる時刻（最後の編集 ＋ 待ち）。編集がまだ無ければ nil（待たない）。
    var quietAt: DispatchTime?
    /// 見えていない範囲も待たずに作る（main が文書全体の結果を同期で待っている）。
    var hurry = false
    /// 止まったとき、作り直していない範囲が残っていた。
    var hasStale = false
    /// 待ちの明けに起こす予約がある。
    var timerPending = false
  }

  private let queue = DispatchSerialQueue(label: "dev.orbe.editor.syntax")
  nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
  private let mailbox: OSAllocatedUnfairLock<Mail>
  private let inbox: AnalysisInbox
  private let cancellation = SyntaxCancellation()
  /// 編集を当てて根を差分で解析した回数（計測が読む）。
  private let parses = OSAllocatedUnfairLock(initialState: 0)
  private let quietDelay: DispatchTimeInterval
  /// 持ち主が付けた番号。結果に添え、起こし直した後に届いた前の裏の仕事の結果を見分けさせる。
  private let generation: Int
  private let layers: SyntaxLayers
  private var text: TextRope
  private var version: Int
  private var roles: RoleRuns
  /// まだ作り直していない範囲（`text` の上）。
  private var stale = IndexSet()
  /// 前に置いてから役割が変わった字（`text` の上）。
  private var changed = IndexSet()
  /// 最後に結果を置いた版と、そのとき作っていた見えている行の依頼の番号。
  private var deposited: Int?
  private var depositedRequest = 0
  /// 今作っている見えている行の依頼の番号。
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

  /// 編集を積む（main）。止まっていれば起こす。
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

  /// 見えている行の区間の配列（最新の版の行）と、その依頼の番号 `request`（渡すたびに進む）。次の区切りから、そこを先に
  /// 作る——待ちの間に止まっていても、そこは待たずに作る。結果はどの依頼の行に対するものかを持つ。
  nonisolated func setVisible(_ lines: [ClosedRange<Int>], request: Int) {
    wakeIfStale { mail in
      mail.visible = lines
      mail.visibleRequest = request
    }
  }

  /// main が結果を同期で待つ間、キューの優先度を上げる（待っている main は優先度を譲らない）。
  nonisolated func boost() {
    queue.async(qos: .userInteractive, flags: .enforceQoS) {}
  }

  /// true の間、見えていない範囲も待たずに作る。main が文書全体の結果を同期で待つ間だけ立てる。
  nonisolated func setHurry(_ hurry: Bool) {
    guard hurry else {
      mailbox.withLock { $0.hurry = false }
      return
    }
    wakeIfStale { $0.hurry = true }
  }

  /// 編集を当てて根を差分で解析した回数。
  nonisolated var parseCount: Int { parses.withLock { $0 } }

  /// 文書を閉じた。走っている解析を打ち切り、以後は何もしない。
  nonisolated func cancel() {
    cancellation.cancel()
  }

  private nonisolated func start() {
    Task.detached(priority: .userInitiated) { [self] in await run() }
  }

  /// 郵便受けを書き換え、作り直していない範囲を残して止まっていれば起こす。
  private nonisolated func wakeIfStale(_ change: @Sendable (inout Mail) -> Void) {
    let wake = mailbox.withLock { mail in
      change(&mail)
      guard !mail.running, mail.hasStale else { return false }
      mail.running = true
      return true
    }
    if wake { start() }
  }

  /// 待ちの明け。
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

  /// 郵便受けの編集を当てて再解析し、作り直す範囲を足す。初めてなら最新の写しを丸ごと解析する。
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

  /// 次に作り直す区間（格子で切る → `SyntaxLayers`）。見えている行に掛かる部分が先。見えていない部分は待ちが明けてから。
  private func nextTarget(shown: IndexSet, quiet: Bool) -> Range<Int>? {
    let part =
      stale.intersection(shown).rangeView.first
      ?? (quiet ? stale.rangeView.first : nil)
    guard let part else { return nil }
    let block = (part.lowerBound / SyntaxLayers.block + 1) * SyntaxLayers.block
    return part.lowerBound..<min(part.upperBound, block)
  }

  /// 区間 1 つを作り直して置く。
  private func rebuild(_ target: Range<Int>, shown: IndexSet) {
    let spans = layers.roles(in: NSRange(target))
    guard !layers.isCancelled else { return }
    stale.formUnion(layers.takeInvalidated())
    changed.formUnion(roles.replace(NSRange(target), with: spans))
    stale.remove(integersIn: target)
    deposit(visibleReady: stale.isDisjoint(with: shown))
  }

  /// 今の版の役割の並びと、前に置いてから役割が変わった字を受け取り箱へ置く。取り込んだ版と、受けた見えている行の依頼には
  /// 必ず 1 つ置く（作り直す範囲が空の版——空の本文や、編集で作り直す範囲が消えた版——でも、見えている行が既に作ってある
  /// 依頼でも、文書が追いついたと分かるように）。
  private func deposit(visibleReady: Bool) {
    let outcome = SyntaxOutcome(
      generation: generation, version: version, roles: roles, changed: changed,
      visibleRequest: shownRequest, visibleReady: visibleReady, complete: stale.isEmpty)
    changed = IndexSet()
    deposited = version
    depositedRequest = shownRequest
    inbox.deposit { $0.syntax.append(outcome) }
  }

  /// 行の区間の配列 `lines` を丸ごと（改行を含む）覆う字の集まり。
  private func units(of lines: [ClosedRange<Int>]) -> IndexSet {
    var units = IndexSet()
    for range in lines.map(range(of:)) {
      units.insert(integersIn: range.location..<NSMaxRange(range))
    }
    return units
  }

  /// 行 `lines` を丸ごと（改行を含む）。本文の外の行は切り詰める。
  private func range(of lines: ClosedRange<Int>) -> NSRange {
    let first = min(max(0, lines.lowerBound), text.lineCount - 1)
    let last = min(max(first, lines.upperBound), text.lineCount - 1)
    let start = text.lineStart(first)
    return NSRange(location: start, length: text.lineEnd(last) - start)
  }
}

/// 構文の裏の仕事の 1 区切りの結果。
struct SyntaxOutcome: Sendable {
  /// 結果を作った裏の仕事の番号。
  let generation: Int
  let version: Int
  let roles: RoleRuns
  /// 前の区切りから役割が変わった字（`version` の本文の上）。
  let changed: IndexSet
  /// 作っていた見えている行の依頼の番号。
  let visibleRequest: Int
  /// その見えている行の作り直しが済んだ。
  let visibleReady: Bool
  /// 文書全体の作り直しが済んだ。
  let complete: Bool
}

/// 構文の裏の仕事がどこまで進んだか（文書が最後に受け取った結果の版で）。
struct SyntaxProgress {
  let version: Int
  let visibleRequest: Int
  let visibleReady: Bool
  let complete: Bool

  /// 版 `version` の本文で裏の仕事を起こした時点。
  static func initial(version: Int) -> SyntaxProgress {
    SyntaxProgress(version: version, visibleRequest: 0, visibleReady: false, complete: false)
  }
}
