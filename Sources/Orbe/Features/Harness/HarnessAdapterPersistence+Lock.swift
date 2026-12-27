import Darwin

private final class KindRWLock: @unchecked Sendable {
  private let lock: UnsafeMutablePointer<pthread_rwlock_t>

  init() {
    lock = .allocate(capacity: 1)
    let rc = pthread_rwlock_init(lock, nil)
    precondition(rc == 0, "pthread_rwlock_init failed: \(rc)")
  }

  deinit {
    pthread_rwlock_destroy(lock)
    lock.deallocate()
  }

  func withReadLock<T>(_ body: () throws -> T) rethrows -> T {
    let rc = pthread_rwlock_rdlock(lock)
    precondition(rc == 0, "pthread_rwlock_rdlock failed: \(rc)")
    defer { pthread_rwlock_unlock(lock) }
    return try body()
  }

  func withWriteLock<T>(_ body: () throws -> T) rethrows -> T {
    let rc = pthread_rwlock_wrlock(lock)
    precondition(rc == 0, "pthread_rwlock_wrlock failed: \(rc)")
    defer { pthread_rwlock_unlock(lock) }
    return try body()
  }
}

extension HarnessAdapterPersistence {
  private static let claudeLock = KindRWLock()
  private static let codexLock = KindRWLock()
  private static let agyLock = KindRWLock()

  private static func rwLock(for kind: HarnessAgentKind) -> KindRWLock {
    switch kind {
    case .claude: claudeLock
    case .codex: codexLock
    case .agy: agyLock
    }
  }

  static func withReadLock<T>(for kind: HarnessAgentKind, _ body: () throws -> T) rethrows -> T {
    try rwLock(for: kind).withReadLock(body)
  }

  static func withWriteLock<T>(for kind: HarnessAgentKind, _ body: () throws -> T) rethrows -> T {
    try rwLock(for: kind).withWriteLock(body)
  }
}
