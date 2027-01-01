import Foundation
import Synchronization

@testable import OrbeMobile

final class FakePushKeys: Sendable {
  struct Locked: Error {}

  private let saved = Mutex<[UUID: PushKeys.Key]>([:])
  private let locked = Mutex(false)

  var isLocked: Bool {
    get { locked.withLock { $0 } }
    set { locked.withLock { $0 = newValue } }
  }

  subscript(mac: UUID) -> PushKeys.Key? {
    get { saved.withLock { $0[mac] } }
    set { saved.withLock { $0[mac] = newValue } }
  }

  var keys: PushKeys {
    PushKeys(
      read: { mac in
        if self.isLocked { throw Locked() }
        return self[mac]
      },
      save: { key, mac in self[mac] = key },
      remove: { mac in self[mac] = nil })
  }
}
