import CoreServices
import Foundation

final class RepoWatcher {
  struct Batch: Equatable {
    var paths: Set<String> = []
    var gitChanged = false
    var nestedGitChanged = false
    var scanAll = false
    var remoteRefsChanged = false

    var isEmpty: Bool { paths.isEmpty && !gitChanged && !nestedGitChanged && !scanAll }

    mutating func merge(_ other: Batch) {
      paths.formUnion(other.paths)
      gitChanged = gitChanged || other.gitChanged
      nestedGitChanged = nestedGitChanged || other.nestedGitChanged
      scanAll = scanAll || other.scanAll
      remoteRefsChanged = remoteRefsChanged || other.remoteRefsChanged
    }
  }

  private var stream: FSEventStreamRef?
  private let onChange: (Batch) -> Void
  private let watched: [(spelling: String, real: String)]
  private let gitDirs: [String]
  private var debounce = BatchDebounce()
  private var timer: DispatchWorkItem?

  init?(roots: [String], gitDirs: [String], onChange: @escaping (Batch) -> Void) {
    self.onChange = onChange
    self.gitDirs = gitDirs.sorted { $0.count > $1.count }
    var seen: Set<String> = []
    watched = roots.compactMap { root in
      let real = Self.realPath(root)
      guard seen.insert(real).inserted else { return nil }
      return (root, real)
    }
    .sorted { $0.real.count > $1.real.count }

    var context = FSEventStreamContext(
      version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil,
      copyDescription: nil)
    let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
      guard let info else { return }
      let watcher = Unmanaged<RepoWatcher>.fromOpaque(info).takeUnretainedValue()
      let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
      watcher.handle(
        paths: Array(list.prefix(count)),
        flags: Array(UnsafeBufferPointer(start: flags, count: count)))
    }
    guard
      let stream = FSEventStreamCreate(
        nil, callback, &context, watched.map(\.real) as CFArray,
        FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.1,
        FSEventStreamCreateFlags(
          kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
            | kFSEventStreamCreateFlagWatchRoot))
    else { return nil }
    FSEventStreamSetDispatchQueue(stream, .main)
    guard FSEventStreamStart(stream) else {
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
      return nil
    }
    self.stream = stream
  }

  deinit {
    timer?.cancel()
    if let stream {
      FSEventStreamStop(stream)
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
    }
  }

  private func handle(paths: [String], flags: [FSEventStreamEventFlags]) {
    var batch = Batch()
    for (path, flag) in zip(paths, flags) {
      if flag & Self.scanAllFlags != 0 {
        batch.scanAll = true
        batch.gitChanged = true
        batch.nestedGitChanged = true
        batch.remoteRefsChanged = true
        continue
      }
      let spelled = respell(path)
      if let gitDir = gitDirs.first(where: { spelled.hasPrefix($0 + "/") }) {
        switch Self.gitDirChange(String(spelled.dropFirst(gitDir.count))) {
        case .state(let remoteRefs):
          batch.gitChanged = true
          if remoteRefs { batch.remoteRefsChanged = true }
        case .nested: batch.nestedGitChanged = true
        case nil: break
        }
      } else if let dotGit = spelled.range(of: "/.git/") {
        let owner = spelled[..<dotGit.lowerBound]
        if !watched.contains(where: { $0.spelling == owner }),
          Self.gitDirChange(String(spelled[dotGit.lowerBound...].dropFirst("/.git".count))) != nil
        {
          batch.nestedGitChanged = true
        }
      } else if !spelled.hasSuffix("/.git") {
        batch.paths.insert(spelled)
      }
    }
    guard !batch.isEmpty else { return }
    arm(at: debounce.note(batch, at: Date()))
  }

  private static let scanAllFlags = FSEventStreamEventFlags(
    kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
      | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped)

  enum GitDirChange: Equatable {
    case state(remoteRefs: Bool)
    case nested
  }

  private static let ignoredGitDirEntries: Set<Substring> = [
    "objects", "logs", "worktrees", "fsmonitor--daemon", "fsmonitor--daemon.ipc",
  ]

  static func gitDirChange(_ sub: String) -> GitDirChange? {
    guard !sub.hasSuffix(".lock") else { return nil }
    let head = sub.dropFirst().prefix { $0 != "/" }
    if head == "modules" { return nestedGitDirChange(sub) }
    guard !ignoredGitDirEntries.contains(head) else { return nil }
    return .state(remoteRefs: isRemoteRefChange(sub))
  }

  private static func nestedGitDirChange(_ sub: String) -> GitDirChange? {
    let components = sub.split(separator: "/").dropFirst(2)
    return components.contains(where: ignoredGitDirEntries.contains) ? nil : .nested
  }

  static func isRemoteRefChange(_ sub: String) -> Bool {
    sub.hasPrefix("/refs/remotes/") || sub == "/refs/remotes" || sub == "/packed-refs"
      || sub == "/reftable" || sub.hasPrefix("/reftable/")
  }

  private func arm(at due: Date) {
    timer?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.fire() }
    timer = work
    DispatchQueue.main.asyncAfter(
      deadline: .now() + max(0, due.timeIntervalSinceNow), execute: work)
  }

  private func fire() {
    timer = nil
    if let batch = debounce.flush(at: Date()) {
      onChange(batch)
    } else if let due = debounce.dueDate {
      arm(at: due)
    }
  }

  private func respell(_ path: String) -> String {
    for place in watched where path == place.real || path.hasPrefix(place.real + "/") {
      return place.spelling + path.dropFirst(place.real.count)
    }
    return path
  }

  private static func realPath(_ path: String) -> String {
    guard let resolved = realpath(path, nil) else { return path }
    defer { free(resolved) }
    return String(cString: resolved)
  }
}
