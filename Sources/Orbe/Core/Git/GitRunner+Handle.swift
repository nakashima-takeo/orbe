import Foundation

extension GitRunner {
  final class Handle: @unchecked Sendable {
    let isAttended: Bool
    private let lock = NSLock()
    private var cancelled = false
    private var attached: [ObjectIdentifier: any GitCancellable] = [:]

    init(attended: Bool = false) {
      isAttended = attended
    }

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
      let targets = lock.withLock {
        cancelled = true
        return Array(attached.values)
      }
      for target in targets { target.cancel() }
    }

    func attach(_ target: any GitCancellable) -> Bool {
      lock.withLock {
        guard !cancelled else { return false }
        attached[ObjectIdentifier(target)] = target
        return true
      }
    }

    func detach(_ target: any GitCancellable) {
      _ = lock.withLock { attached.removeValue(forKey: ObjectIdentifier(target)) }
    }
  }
}

protocol GitCancellable: AnyObject {
  func cancel()
}
