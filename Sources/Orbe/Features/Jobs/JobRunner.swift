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

  /// 保存か、時刻の来た起動に失敗した後、やり直すまでの時間。
  static let saveRetryInterval: TimeInterval = 10

  /// このファイルと拡張（`JobRunner+*.swift`）だけで使う。
  let store: JobStore
  let now: () -> Date
  let clock: TimerClock
  /// 今の Mac のタイムゾーンを読む。
  let readTimeZone: () -> TimeZone
  /// ワークスペースで使えるロールとスキル。ワークスペースが無ければ nil。
  let extensionCatalog: (UUID) -> HarnessExtensionRuntimeView?
  /// ワークスペースのフォルダ。ワークスペースが無ければ nil。
  let workspaceFolder: (UUID) -> String?
  let harness: JobConversations
  /// 開いているタブと、未保存の文書。
  let windowUsage: () -> WorktreeUsage
  let git = JobWorktrees()
  /// macOS が Orbe の動きを抑えるのを止める。返したものを解放すると、止めるのを終える。
  let beginActivity: () -> AnyObject

  var phase = Phase.preparing
  /// アプリの終了を始めた。新しいステップを始めない。
  var isQuitting = false
  var readyWaiters: [() -> Void] = []
  var idleWaiters: [() -> Void] = []

  private(set) var runs = ActiveJobRuns()
  /// 終わっていない実行の、最後に保存した内容。変わった実行は、これと比べて求める。
  private(set) var savedRuns: [UUID: JobRun] = [:]
  /// 保存できていない、ステップと監視コマンドを動かした記録と、作業場の記録と、読めない実行の中断。状態からは求め直せない。
  var unsaved = JobStateChanges()
  /// できごとで起動するきっかけのうち、有効で、ワークスペースがあり、定義とカレンダーを読めるジョブのもの。
  var eventTriggers: [TriggerAddress: EventTrigger] = [:]
  /// `eventTriggers` を作り直せていない。
  var areEventTriggersOutdated = false
  /// 保存に失敗し、`runs` か `worktrees` が DB より先に進んでいる。
  private(set) var isUnsaved = false

  /// 動かしているコマンドのステップ。
  var commands: [StepAddress: RunningCommand] = [:]
  /// 動かしている AI のステップ。受け付けた順に並ぶ。
  var conversations: [RunningConversation] = []
  var isConversationCleanupScheduled = false
  /// 動かしている監視コマンド。
  var checks: [TriggerAddress: RunningCheck] = [:]
  /// `subjob` のステップの時間の上限の予約を、取り消す閉包。
  var subjobTimeouts: [StepAddress: () -> Void] = [:]
  /// 片付けの済んでいない作業場。キーは、作った実行。
  private(set) var worktrees: [UUID: JobWorktree] = [:]
  /// 作っている途中の作業場。キーは、作る実行。
  var creations: [UUID: WorktreeCreation] = [:]
  var reclaimingRepositories: Set<String> = []
  var cancelReclaimRetry: (() -> Void)?
  /// 前の Orbe が残し、止められなかったかもしれないプロセス。
  var leftoverProcesses: [LeftoverProcesses] = []
  /// 実行が落ち着くのを待つもの。
  var runWaiters: [UUID: RunWaiter] = [:]
  var onNotice: ((JobNotice) -> Void)?
  var onWaitEnded: ((ConversationWait) -> Void)?
  /// 実行の終わりを保存したか、記録できなくなってすべての実行を止めた。
  var onRunsEnded: (() -> Void)?
  /// 人が、強制正常かやり直しで、実行を進め直した。
  var onRunResumed: ((_ run: UUID) -> Void)?
  /// 起動の内容を決めるスレッド。ログインシェルの PATH を待つことがあるので、同時に始まったコマンドの数だけスレッドを塞がないように、
  /// 1 本にする。
  let launchQueue = DispatchQueue(label: "dev.orbe.jobs.launch", qos: .userInitiated)

  /// 保存しながら受け付けた、まだ始めていない実行がある。
  private var hasRunsToStart = false
  /// 保存した後に行うこと。行う間に次の 1 周が始まるので、順に取り出す。
  private var followUps: [() -> Void] = []
  private var isFollowingUp = false
  private var timer: DispatchSourceTimer?
  private var cancelSaveRetry: (() -> Void)?

  /// 予定の計算に使う Mac のタイムゾーン。
  var localTimeZone: TimeZone
  /// Mac のタイムゾーンが変わった。変わる前のタイムゾーンで今までの予定を評価してから、`localTimeZone` を入れ替える。
  var isTimeZoneOutdated = false
  var timeZoneObserver: NSObjectProtocol?
  var clockObserver: NSObjectProtocol?
  /// 次に予定を評価する時刻。早すぎる分には、何も起動しないだけで済む。
  var nextEvaluation = Date.distantPast
  /// 次の起動日時。1 日の間に無ければ nil。
  var nextPlannedStart: Date?
  /// macOS が Orbe の動きを抑えるのを止めている。
  var activity: AnyObject?
  /// 時刻の来た起動に失敗し、やり直しを予約している。
  var cancelLaunchRetry: (() -> Void)?

  /// すぐに返る。操作できるようになるのは、`whenReady` で知らせる。
  init(
    folder: URL? = nil, now: @escaping () -> Date = { Date() }, clock: TimerClock = .uptime,
    localTimeZone: @escaping () -> TimeZone = { .current },
    extensionCatalog: @escaping (UUID) -> HarnessExtensionRuntimeView?,
    workspaceFolder: @escaping (UUID) -> String?,
    windowUsage: @escaping () -> WorktreeUsage, harness: JobConversations,
    beginActivity: @escaping () -> AnyObject = JobRunner.preventAppNap
  ) {
    self.now = now
    self.clock = clock
    readTimeZone = localTimeZone
    self.localTimeZone = localTimeZone()
    self.extensionCatalog = extensionCatalog
    self.workspaceFolder = workspaceFolder
    self.windowUsage = windowUsage
    self.harness = harness
    self.beginActivity = beginActivity
    var onFault: ((String) -> Void)?
    store = JobStore.open(folder: folder, now: now()) { onFault?($0) }
    onFault = { [weak self] in self?.abandon($0) }
    store.onRunsRemoved = { [weak self] in self?.scheduleConversationCleanup() }
    timeZoneObserver = NotificationCenter.default.addObserver(
      forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.timeZoneChanged() } }
    clockObserver = NotificationCenter.default.addObserver(
      forName: .NSSystemClockDidChange, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.clockChanged() } }
    store.whenSettled { [weak self] in self?.recover() }
  }
}

// MARK: - 1 周

extension JobRunner {
  /// 操作を 1 周進める。操作できないか、保存できなければ、何も変えずに誤りを投げる。
  /// 操作の対象は、`change` の中で求める。始めに評価する予定が、実行と予定の回を変えることがある。`change` の 2 つ目の引数には、
  /// 実行の状態からは求められない、保存するものを加える。
  func perform<T>(
    _ change: (inout ActiveJobRuns, inout JobStateChanges) throws -> T,
    then body: () -> Void = {}
  ) throws -> T {
    try prepareForOperation(at: currentTime())
    var next = runs
    var changes = JobStateChanges()
    let result = try change(&next, &changes)
    let started = try startAndSave(next, adding: changes)
    for planned in changes.plannedRuns.values {
      nextEvaluation = min(nextEvaluation, planned.startsAt)
      nextPlannedStart = min(nextPlannedStart ?? .distantFuture, planned.startsAt)
    }
    body()
    follow(started)
    return result
  }

  /// 操作できる状態にする。保存できていない変化があると、DB の内容が古い。待つ時間の上限を過ぎた実行が残っていると、もう始まらない実行の
  /// ために、次の起動を見送る。`time` までに時刻の来た起動は、操作より先に行う。後にすると、`cancelPrevious` のジョブで、操作で起動した
  /// 実行を、それより古い予定が中断する。
  func prepareForOperation(at time: Date) throws {
    try requireReady()
    if isUnsaved || runs.nextWaitDeadline.map({ $0 <= time }) == true { try advanceOrThrow() }
    try launchDue(at: time)
  }

  /// 状態を変えずに 1 周進める。保存できなければ、何も変えずに誤りを投げる。
  func advanceOrThrow() throws {
    follow(try startAndSave(runs, adding: JobStateChanges()))
  }

  /// 起きたことを 1 周進める。保存できなくても状態には反映し、新しいステップを始めずに、時間をおいて保存し直す。
  func advance(
    recording attempts: [StepAttemptEvent] = [], checks: [WatchCheckEvent] = [],
    worktrees changed: [UUID: JobWorktree?] = [:],
    _ change: (inout ActiveJobRuns) -> Void = { _ in }
  ) {
    guard phase == .ready else { return }
    var next = runs
    change(&next)
    let changes = JobStateChanges(attempts: attempts, checks: checks, worktrees: changed)
    do { follow(try startAndSave(next, adding: changes)) } catch {
      // DB が使えなくなったときは、`abandon` がすべてを止めている。
      guard phase == .ready else { return }
      NSLog("%@", "[jobs] failed to save runs, retrying: \(error)")
      runs = next
      unsaved = changes.adding(earlier: unsaved)
      apply(changed)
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

  /// 始められるステップを始めた状態にして、保存する。`changes` は、`save` と同じ。
  func startAndSave(
    _ changed: ActiveJobRuns, adding changes: JobStateChanges
  ) throws -> [StepAddress] {
    var next = changed
    var changes = changes
    var started: [StepAddress] = []
    if !isQuitting {
      let capacities = Dictionary(
        uniqueKeysWithValues: try store.resources().map { ($0.name, $0.capacity) })
      started = next.startReady(capacities: capacities, now: now())
    }
    for step in started { decideFolder(of: step.run, in: &next) }
    changes.attempts += started.filter { next.recordsAttempts(of: $0) }.map(StepAttemptEvent.began)
    try save(next, adding: changes)
    return started
  }

  /// 実行の状態を変えずに `changes` を書いてから、`body` を行う。保存できていなかった変化もここで書けたら、止めていた続きを進める。
  func record(_ changes: JobStateChanges, then body: () -> Void = {}) throws {
    let hadUnsaved = isUnsaved
    try save(runs, adding: changes)
    body()
    if hadUnsaved { advance() }
  }

  /// `next` を保存し、今の状態にする。`changes` は、`next` からは求められないもの。その `runs` には、まとめて受け付けた実行と、`next` に
  /// 入っていない、操作した後も終わったままの実行を渡す。受け付けた実行は、渡した順に番号が付き、`next` の内容で保存する。
  /// 保存できていなかった変化も書くが、止めていた続きは進めない。終わった実行があれば、その完了で起動する実行も受け付ける。始めるのは、
  /// 次の 1 周。
  private func save(_ next: ActiveJobRuns, adding changes: JobStateChanges) throws {
    var next = next
    var changes = changes
    let accepted = changes.runs.count
    let ended = try takeEndedRuns(from: &next, &changes)
    noteRuns(next, in: &changes)
    let hasAccepted = changes.runs.count > accepted
    let changed = ended + next.runs.filter { savedRuns[$0.id] != $0 }
    changes.runs = Self.callersFirst(changes.runs + changed)
    changes = changes.adding(earlier: unsaved)
    if changes != JobStateChanges() { try store.save(changes, now: now()) }
    for run in changes.runs { savedRuns[run.id] = run.isEnded ? nil : run }
    let problems = apply(changes.triggers)
    apply(changes.worktrees)
    runs = next
    unsaved = JobStateChanges()
    isUnsaved = false
    hasRunsToStart = hasRunsToStart || hasAccepted
    cancelSaveRetry?()
    cancelSaveRetry = nil
    let notices = takeWaitNotices() + ended.compactMap(JobNotice.init(ended:)) + problems
    followUps += notices.map { notice in { [weak self] in self?.onNotice?(notice) } }
    if !ended.isEmpty { followUps.append { [weak self] in self?.onRunsEnded?() } }
  }

  private func apply(_ changed: [UUID: JobWorktree?]) {
    for (run, worktree) in changed {
      worktrees[run] = worktree.flatMap { $0.state.isSettled ? nil : $0 }
    }
  }

  /// 呼んだ実行が、呼ばれた実行より先に来るように並べる。同じ実行が 2 つあれば、前の位置に、後の内容で置く。
  private static func callersFirst(_ runs: [JobRun]) -> [JobRun] {
    let latest = Dictionary(runs.map { ($0.id, $0) }) { $1 }
    var placed: Set<UUID> = []
    var result: [JobRun] = []
    func place(_ id: UUID) {
      guard let run = latest[id], placed.insert(id).inserted else { return }
      if let caller = run.caller { place(caller.run) }
      result.append(run)
    }
    for run in runs { place(run.id) }
    return result
  }

  /// 始まったステップを動かし、中断した実行のステップを止め、終わった実行の作業場を片付け、タイマーを張り直す。
  func follow(_ started: [StepAddress]) {
    followUps += started.map { step in { [weak self] in self?.begin(step) } }
    followUps.append { [weak self] in self?.stopCancelledSteps() }
    if hasRunsToStart {
      hasRunsToStart = false
      followUps.append { [weak self] in self?.advance() }
    }
    followUps.append { [weak self] in self?.beginStepsWithWorktree() }
    guard !isFollowingUp else { return }
    isFollowingUp = true
    while !followUps.isEmpty { followUps.removeFirst()() }
    isFollowingUp = false
    syncWatching()
    armTimer()
    reclaimWorktrees()
    notifyIfIdle()
    wakeRunWaiters()
  }

  /// 待つ時間の上限と、次に起動するか監視コマンドを動かす時刻と、次の予定に備える時刻の、最も早いものに合わせる。
  /// どれも Mac がスリープしていた間も進むので、壁時計に合わせる。
  func armTimer() {
    syncActivity()
    timer?.cancel()
    timer = nil
    guard phase == .ready, !isUnsaved, !isQuitting else { return }
    let time = currentTime()
    let launch = cancelLaunchRetry == nil ? nextLaunch(after: time) : nil
    let deadlines = [runs.nextWaitDeadline, launch, activityStart(after: time)]
    guard let deadline = deadlines.compactMap(\.self).min() else { return }
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.setEventHandler { [weak self] in
      MainActor.assumeIsolated { self?.tick() }
    }
    timer.schedule(wallDeadline: .now() + max(0, deadline.timeIntervalSince(now())))
    timer.resume()
    self.timer = timer
  }

  /// 動かしているプロセスも、作っている途中の作業場も無い。
  var isIdle: Bool {
    commands.isEmpty && conversations.isEmpty && checks.isEmpty && creations.isEmpty
  }

  /// 動かしているものが終わったら呼ぶ。
  func notifyIfIdle() {
    syncActivity()
    guard isIdle else { return }
    let waiters = idleWaiters
    idleWaiters = []
    for body in waiters { body() }
  }

  /// 記録できなくなったので、すべての実行を止める。記録できないまま動かすと、次の起動で、残ったプロセスを見つけられない。
  func abandon(_ reason: String) {
    discardRuns(reason)
    for step in [StepAddress](commands.keys) + conversations.map(\.address) { stop(step) }
    for check in checks.values { stop(check) }
    for run in creations.keys { stopCreatingWorktree(of: run) }
    onRunsEnded?()
  }

  /// 操作を受け付けず、実行を進めないようにする。動いているコマンドと会話と、作業場の作成は止めない。
  func discardRuns(_ reason: String) {
    phase = .unavailable(reason)
    runs = ActiveJobRuns()
    savedRuns = [:]
    unsaved = JobStateChanges()
    worktrees = [:]
    armTimer()
    cancelSaveRetry?()
    cancelSaveRetry = nil
    cancelLaunchRetry?()
    cancelLaunchRetry = nil
    cancelReclaimRetry?()
    cancelReclaimRetry = nil
    eventTriggers = [:]
    for cancel in subjobTimeouts.values { cancel() }
    subjobTimeouts = [:]
    wakeRunWaiters()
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

  /// 回収を終えて操作を受け付けるときは、前に終わっていなかった実行を `restored` に、片付けの済んでいない作業場を `worktrees` に渡す。
  func settle(
    _ settled: Phase, restored: [JobRun] = [], worktrees unsettled: [UUID: JobWorktree] = [:]
  ) {
    phase = settled
    worktrees = unsettled
    savedRuns = Dictionary(uniqueKeysWithValues: restored.map { ($0.id, $0) })
    runs = ActiveJobRuns(restored)
  }
}
