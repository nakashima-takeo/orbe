import Foundation

/// 面ごとに 1 つ持ち、根が変われば作り直すコミット詳細の共有キャッシュ（同じ面内の Changes グラフと PR コミット・
/// 見出し・一覧の器で共有する）。
///
/// `RootFiles` は未解決の `load` が解決を待つ間だけ握り、解決時・`isLive = false`・`invalidate` で即手放す（非表示の面が
/// 根のサービスを常時保持しない）。`.loaded` は不変キャッシュとして保ち、一括再読込（`reloadIncomplete`）は `.failed` と
/// 進行中の `.loading` を旧ハンドルをキャンセルしたうえで新世代で再起動する。
@MainActor @Observable
final class CommitDetailStore: RootFilesObserver {
  typealias Loader = (
    _ repo: GitRepo, _ oid: String, _ handle: GitRunner.Handle,
    _ completion: @escaping (Result<GitCommitDetail, GitCommitDetailFailure>) -> Void
  ) -> Void

  enum Entry: Equatable {
    case loading
    case loaded(GitCommitDetail)
    case failed(GitCommitDetailFailure)
  }

  let root: String
  private(set) var entries: [String: Entry] = [:]
  private(set) var version = 0

  /// 詳細の読み取りが確定した（`.loaded` または `.failed`）ときに呼ばれる。
  @ObservationIgnored var onEntryDidSettle: ((String, Entry) -> Void)?

  /// 面が見えている間 true。下ろすと解決待ちの `RootFiles` 観測を即手放し、再び立てたときに未解決の `pendingLoad` を再開する。
  @ObservationIgnored var isLive = false {
    didSet {
      guard isLive != oldValue else { return }
      if isLive {
        drainPendingLoad()
      } else {
        stopWaitingForFiles()
      }
    }
  }

  @ObservationIgnored private let injectedFiles: RootFiles?
  @ObservationIgnored private let loader: Loader
  @ObservationIgnored private var waitingFiles: RootFiles?
  @ObservationIgnored private var activeHandles: [String: GitRunner.Handle] = [:]
  @ObservationIgnored private var generations: [String: Int] = [:]
  @ObservationIgnored private var pendingLoad: Set<String> = []
  @ObservationIgnored private var invalidated = false

  init(root: String, files: RootFiles? = nil, loader: Loader? = nil) {
    self.root = root
    self.injectedFiles = files
    self.loader =
      loader ?? { repo, oid, handle, completion in
        repo.commitDetail(oid, handle: handle, completion: completion)
      }
  }

  deinit {
    for handle in activeHandles.values { handle.cancel() }
    if let waitingFiles, Thread.isMainThread {
      MainActor.assumeIsolated { waitingFiles.removeObserver(self) }
    }
  }

  /// 観測と進行中の実行を解除し、以後の応答を破棄する。
  func invalidate() {
    guard !invalidated else { return }
    invalidated = true
    for handle in activeHandles.values { handle.cancel() }
    activeHandles.removeAll()
    pendingLoad.removeAll()
    generations.removeAll()
    onEntryDidSettle = nil
    stopWaitingForFiles()
  }

  /// コミット `oid` の詳細を読み込む。`force == false` で既に `.loading` または `.loaded` なら何もしない。
  /// `isLive == false` の間は `RootFiles` を取得・観測せず、`isLive = true` になった時点で開始する。
  func load(_ oid: String, force: Bool = false) {
    guard !invalidated else { return }
    if !force, let existing = entries[oid] {
      switch existing {
      case .loading, .loaded: return
      case .failed: break
      }
    }
    activeHandles.removeValue(forKey: oid)?.cancel()
    generations[oid, default: 0] &+= 1
    entries[oid] = .loading
    version &+= 1
    pendingLoad.insert(oid)
    if isLive { drainPendingLoad() }
  }

  /// 対象 OID 群のうち `.failed` または進行中の `.loading` のものを新世代で再起動する（`.loaded` と未登録は対象外）。
  func reloadIncomplete(_ oids: some Sequence<String>) {
    var seen: Set<String> = []
    for oid in oids where seen.insert(oid).inserted {
      switch entries[oid] {
      case .failed?, .loading?:
        load(oid, force: true)
      case .loaded?, nil:
        break
      }
    }
  }

  func detail(oid: String) -> GitCommitDetail? {
    guard case .loaded(let detail)? = entries[oid] else { return nil }
    return detail
  }

  func file(oid: String, path: String) -> GitCommitDetail.File? {
    detail(oid: oid)?.files.first { $0.path == path }
  }

  func hasFiles(oid: String) -> Bool {
    detail(oid: oid).map { !$0.files.isEmpty } ?? false
  }

  // MARK: - RootFilesObserver

  func rootFiles(_ files: RootFiles, filesDidChange change: RootFiles.Change) {}
  func rootFilesStatusDidChange(_ files: RootFiles) {}
  func rootFiles(_ files: RootFiles, versionDidChange version: RootFiles.Version) {}

  func rootFilesDidResolve(_ files: RootFiles) {
    stopWaitingForFiles()
    guard isLive, !invalidated, !pendingLoad.isEmpty else { return }
    resolvePendingLoad(using: files)
  }

  // MARK: - 内部

  private func currentFiles() -> RootFiles {
    injectedFiles ?? waitingFiles ?? RootFiles.shared(for: root)
  }

  private func startWaitingForFiles(_ files: RootFiles) {
    guard waitingFiles !== files else { return }
    stopWaitingForFiles()
    waitingFiles = files
    files.addObserver(self)
  }

  private func stopWaitingForFiles() {
    guard let files = waitingFiles else { return }
    waitingFiles = nil
    files.removeObserver(self)
  }

  private func drainPendingLoad() {
    guard isLive, !invalidated, !pendingLoad.isEmpty else { return }
    let files = currentFiles()
    if files.isResolved {
      stopWaitingForFiles()
      resolvePendingLoad(using: files)
    } else {
      startWaitingForFiles(files)
    }
  }

  private func resolvePendingLoad(using files: RootFiles) {
    let pending = Array(pendingLoad)
    pendingLoad.removeAll()
    if let repo = files.repo {
      for oid in pending where entries[oid] == .loading {
        startLoad(oid, in: repo)
      }
    } else {
      for oid in pending where entries[oid] == .loading {
        activeHandles.removeValue(forKey: oid)?.cancel()
        settle(oid, .failed(.failed))
      }
    }
  }

  private func startLoad(_ oid: String, in repo: GitRepo) {
    let generation = generations[oid] ?? 0
    activeHandles.removeValue(forKey: oid)?.cancel()
    let handle = GitRunner.Handle()
    activeHandles[oid] = handle
    loader(repo, oid, handle) { [weak self] result in
      guard let self, !self.invalidated, self.generations[oid] == generation else { return }
      self.activeHandles.removeValue(forKey: oid)
      let entry: Entry =
        switch result {
        case .success(let detail): .loaded(detail)
        case .failure(let failure): .failed(failure)
        }
      self.settle(oid, entry)
    }
  }

  private func settle(_ oid: String, _ entry: Entry) {
    entries[oid] = entry
    version &+= 1
    onEntryDidSettle?(oid, entry)
  }
}
