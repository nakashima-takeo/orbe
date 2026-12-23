import Foundation
import OrbeJobCore

/// ジョブの実行の、唯一の持ち主。状態（`ActiveJobRuns`）と保存（`JobStore`）を持ち、外からは変えられないようにする。別の所から
/// 削除や書き換えができると、動いているコマンドを止めずに記録だけが消える。
///
/// 何かが起きるたびに、状態を 1 周進める。変わったものをまとめて保存してから、始まったステップを動かし、中断した実行のステップを止める。
@MainActor
final class JobRunner {
  enum Phase: Equatable {
    /// ジョブ DB を開き、前の Orbe が残したプロセスを止めている。
    case preparing
    case ready
    case unavailable(String)
  }

  /// 保存に失敗した後、保存し直すまでの時間。
  static let saveRetryInterval: TimeInterval = 10

  /// このファイルと拡張（`JobRunner+*.swift`）だけで使う。
  let store: JobStore
  let now: () -> Date
  let clock: TimerClock
  /// ワークスペースのフォルダ。ワークスペースが無ければ nil。
  let workspaceFolder: (UUID) -> String?

  var phase = Phase.preparing
  /// アプリの終了を始めた。新しいステップを始めない。
  var isQuitting = false
  var readyWaiters: [() -> Void] = []
  var idleWaiters: [() -> Void] = []

  private(set) var runs = ActiveJobRuns()
  /// 終わっていない実行の、最後に保存した内容。変わった実行は、これと比べて求める。
  private var savedRuns: [UUID: JobRun] = [:]
  /// 保存できていない、ステップを動かした記録。状態からは求め直せない。
  private var unsavedAttempts: [StepAttemptEvent] = []
  /// 保存に失敗し、`runs` が DB より先に進んでいる。
  private(set) var isUnsaved = false

  /// 動かしているコマンドのステップ。
  var commands: [StepAddress: RunningCommand] = [:]
  /// `subjob` のステップの時間の上限の予約を、取り消す閉包。
  var subjobTimeouts: [StepAddress: () -> Void] = [:]
  /// 起動の内容を決めるスレッド。ログインシェルの PATH を待つことがあるので、同時に始まったコマンドの数だけスレッドを塞がないように、
  /// 1 本にする。
  let launchQueue = DispatchQueue(label: "dev.orbe.jobs.launch", qos: .userInitiated)

  /// 保存した後に行うこと。行う間に次の 1 周が始まるので、順に取り出す。
  private var followUps: [() -> Void] = []
  private var isFollowingUp = false
  private var waitTimer: DispatchSourceTimer?
  private var cancelSaveRetry: (() -> Void)?

  /// すぐに返る。操作できるようになるのは、`whenReady` で知らせる。
  init(
    folder: URL? = nil, now: @escaping () -> Date = { Date() }, clock: TimerClock = .uptime,
    workspaceFolder: @escaping (UUID) -> String?
  ) {
    self.now = now
    self.clock = clock
    self.workspaceFolder = workspaceFolder
    var onFault: ((String) -> Void)?
    store = JobStore.open(folder: folder, now: now()) { onFault?($0) }
    onFault = { [weak self] in self?.abandon($0) }
    store.whenSettled { [weak self] in self?.recover() }
  }
}

// MARK: - 1 周

extension JobRunner {
  /// 操作を 1 周進める。操作できないか、保存できなければ、何も変えずに誤りを投げる。
  func perform<T>(_ change: (inout ActiveJobRuns) throws -> T) throws -> T {
    try prepareForOperation()
    var next = runs
    let result = try change(&next)
    follow(try startAndSave(next, recording: []))
    return result
  }

  /// 操作できる状態にする。保存できていない変化があると、DB の内容が古い。
  func prepareForOperation() throws {
    try requireReady()
    guard isUnsaved else { return }
    try save(runs)
    advance()
  }

  /// 起きたことを 1 周進める。保存できなくても状態には反映し、新しいステップを始めずに、時間をおいて保存し直す。
  func advance(
    recording events: [StepAttemptEvent] = [], _ change: (inout ActiveJobRuns) -> Void = { _ in }
  ) {
    guard phase == .ready else { return }
    var next = runs
    change(&next)
    do { follow(try startAndSave(next, recording: events)) } catch {
      // DB が使えなくなったときは、`abandon` がすべてを止めている。
      guard phase == .ready else { return }
      NSLog("%@", "[jobs] failed to save runs, retrying: \(error)")
      runs = next
      unsavedAttempts += events
      isUnsaved = true
      if cancelSaveRetry == nil {
        let retryAt = clock.now() + Self.saveRetryInterval
        cancelSaveRetry = clock.schedule(retryAt, .main) { [weak self] in
          self?.cancelSaveRetry = nil
          self?.advance()
        }
      }
      follow([])
    }
  }

  private func startAndSave(
    _ changed: ActiveJobRuns, recording events: [StepAttemptEvent]
  ) throws -> [StepAddress] {
    var next = changed
    var started: [StepAddress] = []
    if !isQuitting {
      let capacities = Dictionary(
        uniqueKeysWithValues: try store.resources().map { ($0.name, $0.capacity) })
      started = next.startReady(capacities: capacities, now: now())
    }
    for step in started { decideFolder(of: step.run, in: &next) }
    let began = started.filter { next.isCommand($0) }.map(StepAttemptEvent.began)
    try save(next, recording: events + began)
    return started
  }

  /// `next` を保存し、今の状態にする。`ended` は、`next` に入っていない、操作した後も終わったままの実行。
  func save(
    _ next: ActiveJobRuns, recording events: [StepAttemptEvent] = [], ended: [JobRun] = []
  ) throws {
    var next = next
    let ended = next.takeEnded().reversed() + ended
    let changes = JobStateChanges(
      runs: Self.callersFirst(ended + next.runs.filter { savedRuns[$0.id] != $0 }),
      attempts: unsavedAttempts + events)
    if !changes.runs.isEmpty || !changes.attempts.isEmpty { try store.save(changes, now: now()) }
    for run in changes.runs { savedRuns[run.id] = run.isEnded ? nil : run }
    runs = next
    unsavedAttempts = []
    isUnsaved = false
    cancelSaveRetry?()
    cancelSaveRetry = nil
  }

  /// 呼んだ実行が、呼ばれた実行より先に来るように並べる。
  private static func callersFirst(_ runs: [JobRun]) -> [JobRun] {
    let byID = Dictionary(uniqueKeysWithValues: runs.map { ($0.id, $0) })
    var placed: Set<UUID> = []
    var result: [JobRun] = []
    func place(_ run: JobRun) {
      guard placed.insert(run.id).inserted else { return }
      if let caller = run.caller.flatMap({ byID[$0.run] }) { place(caller) }
      result.append(run)
    }
    runs.forEach(place)
    return result
  }

  /// 始まったステップを動かし、中断した実行のステップを止め、次の上限に合わせる。
  private func follow(_ started: [StepAddress]) {
    followUps += started.map { step in { [weak self] in self?.begin(step) } }
    followUps.append { [weak self] in self?.stopCancelledSteps() }
    guard !isFollowingUp else { return }
    isFollowingUp = true
    while !followUps.isEmpty { followUps.removeFirst()() }
    isFollowingUp = false
    armWaitTimer()
    notifyIfIdle()
  }

  /// 待つ時間の上限は、Mac がスリープしていた間も数えるので、壁時計に合わせる。
  private func armWaitTimer() {
    waitTimer?.cancel()
    waitTimer = nil
    guard !isUnsaved, !isQuitting, let deadline = runs.nextWaitDeadline else { return }
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.setEventHandler { [weak self] in
      MainActor.assumeIsolated { self?.advance() }
    }
    timer.schedule(wallDeadline: .now() + max(0, deadline.timeIntervalSince(now())))
    timer.resume()
    waitTimer = timer
  }

  func notifyIfIdle() {
    guard commands.isEmpty else { return }
    let waiters = idleWaiters
    idleWaiters = []
    for body in waiters { body() }
  }

  /// 記録できなくなったので、すべての実行を止める。記録できないまま動かすと、次の起動で、残ったプロセスを見つけられない。
  func abandon(_ reason: String) {
    phase = .unavailable(reason)
    runs = ActiveJobRuns()
    savedRuns = [:]
    unsavedAttempts = []
    waitTimer?.cancel()
    waitTimer = nil
    cancelSaveRetry?()
    cancelSaveRetry = nil
    for cancel in subjobTimeouts.values { cancel() }
    subjobTimeouts = [:]
    for step in commands.keys { stop(step) }
  }
}

extension JobRunner {
  /// 始まったステップの実行の、動くフォルダを決める。決められない実行のステップは、始めるときに失敗にする。
  private func decideFolder(of id: UUID, in runs: inout ActiveJobRuns) {
    guard let run = runs[id], run.directory == nil else { return }
    let folder: String?
    switch run.definition.location {
    case .worktree: folder = nil
    case .workspace: folder = workspaceFolder(run.workspace)
    case nil:
      folder = run.caller.map { runs[$0.run]?.directory } ?? workspaceFolder(run.workspace)
    }
    if let folder { runs.update(id) { $0.setDirectory(folder) } }
  }

  func requireReady() throws {
    switch phase {
    case .preparing:
      throw JobStoreError.unavailable(
        store.unavailableReason ?? "the processes left by the previous Orbe are being stopped")
    case .unavailable(let reason): throw JobStoreError.unavailable(reason)
    case .ready where isQuitting: throw JobStoreError.unavailable("Orbe is quitting")
    case .ready: return
    }
  }

  /// 操作できるか、使えないかが決まったら呼ぶ。決まっていれば、その場で呼ぶ。
  func whenReady(_ body: @escaping () -> Void) {
    if phase == .preparing { readyWaiters.append(body) } else { body() }
  }

  /// 回収を終えて操作を受け付けるときは、前に終わっていなかった実行を `restored` に渡す。
  func settle(_ settled: Phase, restored: [JobRun] = []) {
    phase = settled
    savedRuns = Dictionary(uniqueKeysWithValues: restored.map { ($0.id, $0) })
    runs = ActiveJobRuns(restored)
  }

  func notifyReady() {
    let waiters = readyWaiters
    readyWaiters = []
    for body in waiters { body() }
  }
}

extension ActiveJobRuns {
  fileprivate func isCommand(_ step: StepAddress) -> Bool {
    if case .command = self[step.run]?.definition.step(step.step).action { true } else { false }
  }
}
