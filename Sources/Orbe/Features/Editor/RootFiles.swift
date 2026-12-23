import Foundation
import OrbeEditorCore

/// 根（`GitWorktreeRoot.root(of:)` の値）1 つにつき 1 つの、監視・git 状態・一覧・新規作成・版の本文・差分の行数・git の
/// 書き込みを担うサービス。握る者（文書の結線・面のツリー・プロジェクト検索・diff・ソース管理パネル）がいる間だけ生き、離されれば監視が止まる。書き込みが
/// 完了を返すまでは、その返りを待つ処理も握る（→ `RootFiles+Writes`）。
///
/// git 管理下かどうかはここで決める: 根に `.git` があれば `GitRepo` を開き、git の綴りを正規形に揃えて根と
/// 一致したときだけ管理下（status・版の本文・git dir の監視・書き込みを持つ）。`GitRepo.root` との突き合わせは
/// ここ 1 か所に閉じる。管理外なら監視と一覧・新規作成だけが働く。
///
/// 観測は 2 本の取り直しで成る——status と、版の本文（関心のある（パス, 版）ごとの OID → 変わった OID の blob）。版は
/// index と HEAD で、文書の底（baseline）と diff の両側が同じ 1 か所の本文を引く。両者にデータの依存は無く、根ごとに
/// 別々に直列化し、どちらも実行中に来た要求は「終わったらもう 1 回」に畳む（版の本文は同じ周に来た要求も 1 本に
/// まとめる——`requestVersionRefresh`）。古い結果が後から乗らない（index や HEAD が動けば監視が取り直す。status と
/// 版の本文は別々の git 起動で読むので同一時点の保証は無い）。別々にするのは、版の本文の取得が smudge filter
/// （git-lfs のネットワーク等）で遅くなりうるから——その後ろにバッジと書き込みの完了を並べない。
@MainActor
final class RootFiles {
  private final class WeakRef {
    weak var value: RootFiles?
    init(_ value: RootFiles) { self.value = value }
  }

  private static var registry: [String: WeakRef] = [:]

  /// 生きているサービスがあればそれを、無ければ作って返す。返ったものを強参照で握る者がいる間だけ生きる。
  static func shared(for root: String) -> RootFiles {
    registry = registry.filter { $0.value.value != nil }
    if let live = registry[root]?.value { return live }
    let files = RootFiles(root: root)
    registry[root] = WeakRef(files)
    return files
  }

  let root: String
  let runner: GitRunner
  /// nil = 管理外（または解決前）。
  private(set) var repo: GitRepo?
  /// ディスクの綴りと git の綴りの突き合わせの規則。管理下と決まるときに 1 回だけ読む。
  private(set) var spelling = GitPathSpelling.exact
  /// git 管理下かの判定が済んだか。
  private(set) var isResolved = false
  /// 最後に成功した取り直しの結果（git 管理下のみ。失敗では変わらない）。
  private(set) var status: GitStatus?
  private var observations: [Observation] = []
  /// 根の監視。git 管理下と分かっても張り替えない（張り替えの隙間に届いたイベントが落ちる）。
  private var rootWatcher: RepoWatcher?
  /// git dir（gitDir・commonDir）の監視。管理下と分かったときに足す。
  private var gitWatcher: RepoWatcher?
  /// 関心のある版 → OID と本文の状態。
  private(set) var versions: [Version: Settled] = [:]
  /// 関心のある差分の行数（→ `RootFiles+LineCounts`）。
  let lineCounts = LineCounts()
  private var statusJob = RefreshJob()
  private var versionJob = RefreshJob()
  /// 版の本文の取り直しを、次の周に始めると決めてある。
  private var versionRefreshIsScheduled = false
  /// 次に始まる status の取り直しが済んだら呼ぶもの（書き込みの完了・diff の初めての位置決め）。
  private var statusWaiters: [() -> Void] = []
  /// 次に始まる版の本文の取り直しが済んだら呼ぶもの（diff の初めての位置決め）。
  private var versionWaiters: [() -> Void] = []
  /// 同じ worktree の index への書き込みの順番待ち（先頭から 1 つずつ走らせる）。
  var queuedWrites: [QueuedWrite] = []
  var isWriting = false

  /// 取り直し 1 本の直列化。実行中に来た要求は「終わったらもう 1 回」に畳む。
  private struct RefreshJob {
    var isRunning = false
    var again = false
  }

  private struct Observation {
    weak var observer: RootFilesObserver?
    var versions: Set<Version>
    let counted: Set<CountedDiff>

    var isLive: Bool { observer != nil }
  }

  /// 生きている観測者（`observer` が解けた `Observation`）。
  private struct LiveObservation {
    let observer: RootFilesObserver
    let versions: Set<Version>
    let counted: Set<CountedDiff>
  }

  /// blob の取得が git の失敗で落ちた回数（版 → その OID と回数）。`blobFailureBudget` 回で諦める。
  private var blobFailures: [Version: (oid: String, count: Int)] = [:]
  /// 同じ OID を取り直す上限。一時失敗（LFS のネットワーク等）は次の取り直しで回復させ、恒久失敗
  /// （必須 filter の欠落・打ち切り）を毎バッチ回さない——smudge が監視対象へ書く自走ループも閉じる。
  static let blobFailureBudget = 3
  private static let utf8BOM = Data([0xEF, 0xBB, 0xBF])

  init(root: String, runner: GitRunner = .shared) {
    self.root = root
    self.runner = runner
    rootWatcher = watch(roots: [root], gitDirs: [])
    guard FileManager.default.fileExists(atPath: (root as NSString).appendingPathComponent(".git"))
    else {
      isResolved = true
      return
    }
    GitRepo.open(cwd: root, runner: runner) { [weak self] repo in
      guard let self else { return }
      guard let repo, GitWorktreeRoot.normalizedPath(repo.root) == self.root else {
        isResolved = true
        releaseWaiters()
        notify { $0.rootFilesDidResolve(self) }
        return
      }
      repo.readPathSpelling { [weak self] in self?.manage(repo, spelling: $0) }
    }
  }

  /// 根が git 管理下と決まった。
  private func manage(_ repo: GitRepo, spelling: GitPathSpelling) {
    isResolved = true
    self.repo = repo
    self.spelling = spelling
    let gitDirs = [repo.gitDir, repo.commonDir]
    gitWatcher = watch(roots: gitDirs, gitDirs: gitDirs)
    requestStatusRefresh()
    requestVersionRefresh()
    notify { $0.rootFilesDidResolve(self) }
  }

  // MARK: - 観測者

  /// weak に持つ。`versions` は本文を追う版、`counted` は行数を数える差分。追う集合は生きている観測者の関心の和集合で、
  /// 観測者が消えれば関心も消える。既に取れている版の状態は `state(of:)` で同期に引ける。
  func addObserver(
    _ observer: RootFilesObserver, versions: Set<Version> = [], counted: Set<CountedDiff> = []
  ) {
    prune()
    observations.append(Observation(observer: observer, versions: versions, counted: counted))
    if !versions.isEmpty { requestVersionRefresh() }
    if !counted.isEmpty { requestLineCountsRefresh() }
  }

  /// 観測者の関心を置き換える（diff の rename の元パスが変わったときなど）。増えた版があれば取り直す。
  func setVersions(_ versions: Set<Version>, for observer: RootFilesObserver) {
    guard let index = observations.firstIndex(where: { $0.observer === observer }) else { return }
    let added = !versions.subtracting(observations[index].versions).isEmpty
    observations[index].versions = versions
    dropUnwanted()
    if added { requestVersionRefresh() }
  }

  func removeObserver(_ observer: RootFilesObserver) {
    observations.removeAll { !$0.isLive || $0.observer === observer }
    dropUnwanted()
  }

  private func prune() {
    guard observations.contains(where: { !$0.isLive }) else { return }
    observations.removeAll { !$0.isLive }
    dropUnwanted()
  }

  /// 生きている観測者だけ（死んだ要素は次の観測者の出入りで `prune` が捨てる）。読む側は必ずここを通る。
  private var live: [LiveObservation] {
    observations.compactMap { observation in
      observation.observer.map {
        LiveObservation(observer: $0, versions: observation.versions, counted: observation.counted)
      }
    }
  }

  /// 生きている観測者の関心の和集合。
  private var interests: Set<Version> {
    live.reduce(into: Set<Version>()) { $0.formUnion($1.versions) }
  }

  /// 生きている観測者の、行数を数える差分の和集合。
  var countedDiffs: Set<CountedDiff> {
    live.reduce(into: Set<CountedDiff>()) { $0.formUnion($1.counted) }
  }

  private func dropUnwanted() {
    let wanted = interests
    versions = versions.filter { wanted.contains($0.key) }
    blobFailures = blobFailures.filter { wanted.contains($0.key) }
    lineCounts.keep(countedDiffs)
  }

  // MARK: - 知らせと待ち手

  func notify(_ body: (RootFilesObserver) -> Void) {
    for observation in live { body(observation.observer) }
  }

  /// 管理外と分かった——判定の前に付けた待ち手を呼ぶ（取り直しは起きない）。
  private func releaseWaiters() {
    let waiters = statusWaiters + versionWaiters
    statusWaiters = []
    versionWaiters = []
    for waiter in waiters { waiter() }
  }

  // MARK: - status の取り直し

  /// status を取り直す。`then` は、この要求の後に始まる取り直しが済んだら（通知した・値が同じ・git の失敗のどれでも）
  /// 呼ぶ——実行中の取り直しは要求より前の状態を読んでいるかもしれないので、それには付けない。管理外ならすぐ呼び、
  /// 管理下かの判定の前なら、判定の後に始まる最初の取り直しに付ける（管理外と分かれば、そのとき呼ぶ）。
  func requestStatusRefresh(then waiter: (() -> Void)? = nil) {
    guard repo != nil || !isResolved else {
      waiter?()
      return
    }
    if let waiter { statusWaiters.append(waiter) }
    guard repo != nil else { return }
    if statusJob.isRunning {
      statusJob.again = true
      return
    }
    refreshStatus()
  }

  private func refreshStatus() {
    guard let repo else { return }
    statusJob.isRunning = true
    let waiters = statusWaiters
    statusWaiters = []
    repo.status(comparedTo: status, spelling: spelling) { [weak self] read in
      guard let self else { return }
      publish(read)
      // 通知と待ち手を呼ぶ間も「実行中」を保つ——その中から取り直しを求められても（書き込みの完了の中で次の書き込みを
      // 始める等）、ここで 2 本目を並走させず「もう 1 回」に畳む。
      for waiter in waiters { waiter() }
      requestLineCountsRefresh()
      statusJob.isRunning = false
      if statusJob.again {
        statusJob.again = false
        refreshStatus()
      }
    }
  }

  /// git の一時失敗では前の status を保つ——「最後に成功した取り直しの結果」が status の意味で、失敗のたびにバッジが
  /// 消えて戻らないため。比べる相手は取り直しを始めたときの status で、取り直しは直列なので今の値と同じ。
  ///
  /// 置き換えた status は裏で手放す。観測者は通知の中で新しい値へ持ち替えるので、裏へ渡した参照が最後になる——未追跡が
  /// 多いと数万の文字列の解放になり、main に載せない。
  private func publish(_ read: GitStatusRead) {
    guard case .changed(let status) = read else { return }
    let replaced = self.status
    self.status = status
    notify { $0.rootFilesStatusDidChange(self) }
    DispatchQueue.global(qos: .utility).async { withExtendedLifetime(replaced) {} }
  }

  // MARK: - 版の本文の取り直し

  /// 版の本文を取り直す。`then` は、この要求の後に始まる取り直しが済んだら（変わった版を知らせた後。git の失敗でも）
  /// 呼ぶ——管理外・判定の前の扱いも、status の `requestStatusRefresh(then:)` と同じ。
  ///
  /// 取り直しは次の周に始め、それまでに来た要求を 1 本にまとめる。観測者は関心を申告するたびに要求するので、diff を
  /// 開くと文書の結線と diff が同じ周に申告し、diff はさらに待ち手付きで要求する——すぐ始めると、待ち手は最初の 1 本の
  /// 後の 2 本目に付く。
  func requestVersionRefresh(then waiter: (() -> Void)? = nil) {
    guard repo != nil || !isResolved else {
      waiter?()
      return
    }
    if let waiter { versionWaiters.append(waiter) }
    guard repo != nil else { return }
    if versionJob.isRunning {
      versionJob.again = true
      return
    }
    guard !versionRefreshIsScheduled else { return }
    versionRefreshIsScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      versionRefreshIsScheduled = false
      refreshVersions()
    }
  }

  /// 関心のある版の OID を版ごとに 1 回で引き、OID が変わったファイルだけ本文を取る。サブモジュールはコミットを状態に
  /// する（blob を取らない）。
  private func refreshVersions() {
    guard let repo else { return }
    versionJob.isRunning = true
    let waiters = versionWaiters
    versionWaiters = []
    let interests = self.interests
    let index = interests.filter { $0.revision == .index }.map(\.path).sorted()
    let head = interests.filter { $0.revision == .head }.map(\.path).sorted()
    repo.indexEntries(relativePaths: index, spelling: spelling) { [weak self] indexOIDs in
      repo.headEntries(relativePaths: head) { [weak self] headOIDs in
        guard let self else { return }
        var changed: [Version] = []
        var fetch: [(version: Version, oid: String)] = []
        let ordered = interests.sorted {
          $0.path != $1.path ? $0.path < $1.path : $0.revision == .index
        }
        for version in ordered {
          // OID の一覧を git から取れなければ、状態を持っている版は前を保ち（一時失敗で消さない）、まだ状態の無い版は
          // 「取れない」にする——関心を申告した者が、決まらない状態のまま待ち続けない。次の取り直しで取れれば置き換わる。
          guard let oids = version.revision == .index ? indexOIDs : headOIDs else {
            if versions[version] == nil {
              versions[version] = .failed(oid: nil)
              changed.append(version)
            }
            continue
          }
          switch oids[version.path] {
          case .file(let oid)?:
            if versions[version]?.blobOid != oid {
              fetch.append((version, oid))
            }
          case .intentToAdd?:
            blobFailures[version] = nil
            if versions[version]?.state != .intentToAdd { changed.append(version) }
            versions[version] = .intentToAdd
          case .submodule(let commit)?:
            blobFailures[version] = nil
            if versions[version]?.state != .submodule(commit) { changed.append(version) }
            versions[version] = .submodule(commit)
          case nil:
            blobFailures[version] = nil
            if versions[version]?.state != .absent { changed.append(version) }
            versions[version] = .absent
          }
        }
        fetchBlobs(fetch[...], changed: changed, waiters: waiters)
      }
    }
  }

  /// 変わった OID の blob を 1 つずつ取る（並列に投げない）。
  private func fetchBlobs(
    _ pending: ArraySlice<(version: Version, oid: String)>, changed: [Version],
    waiters: [() -> Void]
  ) {
    guard let repo, let next = pending.first else {
      finish(changed: changed, waiters: waiters)
      return
    }
    repo.blob(oid: next.oid, relativePath: next.version.path) { [weak self] data in
      guard let self else { return }
      var changed = changed
      let version = next.version
      // git の失敗（smudge の失敗・打ち切り。一時的でありうる）は上限までは OID を焼かず、次の取り直しで同じ OID を
      // 取り直す——前の本文（`.text`）を持つ版は前を保ち、それ以外（まだ状態の無い版・`.absent`・`.intentToAdd` 等、
      // 前の本文を持たない版）は OID 無しの「取れない」にする（決まらない状態や事実と違う前の状態のまま待ち続けない）。
      // 上限に達したら OID ごと「取れない」を焼き、OID が変わるまで諦める。
      // UTF-8 でない中身は恒久なので即座に OID ごと「読めない」を記録する。
      let settled: Settled?
      if let data {
        blobFailures[version] = nil
        let body = data.starts(with: Self.utf8BOM) ? data.dropFirst(Self.utf8BOM.count) : data
        settled =
          String(data: body, encoding: .utf8).map { .text($0, oid: next.oid) }
          ?? .notText(oid: next.oid)
      } else {
        let previous = blobFailures[version]
        let count = (previous?.oid == next.oid ? previous?.count ?? 0 : 0) + 1
        blobFailures[version] = (next.oid, count)
        if count >= Self.blobFailureBudget {
          settled = .failed(oid: next.oid)
        } else if case .text = versions[version] {
          settled = nil
        } else {
          settled = .failed(oid: nil)
        }
      }
      if let settled {
        if versions[version]?.state != settled.state { changed.append(version) }
        versions[version] = settled
      }
      fetchBlobs(pending.dropFirst(), changed: changed, waiters: waiters)
    }
  }

  private func finish(changed: [Version], waiters: [() -> Void]) {
    // 連鎖の最中に関心が消えた版（取り始めたときの集合で走り切る）を書き戻さない。
    dropUnwanted()
    for observation in live {
      for version in changed where observation.versions.contains(version) {
        observation.observer.rootFiles(self, versionDidChange: version)
      }
    }
    for waiter in waiters { waiter() }
    versionJob.isRunning = false
    if versionJob.again {
      versionJob.again = false
      refreshVersions()
    }
  }
}
