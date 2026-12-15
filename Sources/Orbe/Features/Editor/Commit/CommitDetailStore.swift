import Foundation

/// 根ごとに 1 つ持つコミット詳細の共有キャッシュ。Changes のグラフ・PR のコミット・見出し・一覧の器が同じストアを参照する。
///
/// `RootFiles` の git 管理下判定が済む前に要求された読み込みは `pendingLoad` へ積み、`rootFilesDidResolve` で起動する。
/// `.loaded` は不変キャッシュとして保ち、一括再読込（`reloadIncomplete`）は `.failed` と進行中の `.loading` を新世代で再起動する。
@MainActor @Observable
final class CommitDetailStore: RootFilesObserver {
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

  @ObservationIgnored private let files: RootFiles
  @ObservationIgnored private var generations: [String: Int] = [:]
  @ObservationIgnored private var pendingLoad: Set<String> = []
  @ObservationIgnored private var invalidated = false

  init(root: String, files: RootFiles? = nil) {
    self.root = root
    self.files = files ?? RootFiles.shared(for: root)
    self.files.addObserver(self)
  }

  deinit {
    let files = self.files
    if Thread.isMainThread {
      MainActor.assumeIsolated { files.removeObserver(self) }
    }
  }

  /// 観測を解除し、以後の応答を破棄する。
  func invalidate() {
    guard !invalidated else { return }
    invalidated = true
    pendingLoad.removeAll()
    generations.removeAll()
    onEntryDidSettle = nil
    files.removeObserver(self)
  }

  /// コミット `oid` の詳細を読み込む。`force == false` で既に `.loading` または `.loaded` なら何もしない。
  func load(_ oid: String, force: Bool = false) {
    guard !invalidated else { return }
    if !force, let existing = entries[oid] {
      switch existing {
      case .loading, .loaded: return
      case .failed: break
      }
    }
    entries[oid] = .loading
    version &+= 1
    if let repo = files.repo {
      pendingLoad.remove(oid)
      startLoad(oid, in: repo)
    } else if !files.isResolved {
      pendingLoad.insert(oid)
    } else {
      generations[oid, default: 0] &+= 1
      settle(oid, .failed(.failed))
    }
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
    guard !invalidated, !pendingLoad.isEmpty else { return }
    let pending = Array(pendingLoad)
    pendingLoad.removeAll()
    if let repo = files.repo {
      for oid in pending where entries[oid] == .loading {
        startLoad(oid, in: repo)
      }
    } else {
      for oid in pending where entries[oid] == .loading {
        generations[oid, default: 0] &+= 1
        settle(oid, .failed(.failed))
      }
    }
  }

  // MARK: - 内部

  private func startLoad(_ oid: String, in repo: GitRepo) {
    let generation = (generations[oid] ?? 0) &+ 1
    generations[oid] = generation
    repo.commitDetail(oid) { [weak self] result in
      guard let self, !self.invalidated, self.generations[oid] == generation else { return }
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
