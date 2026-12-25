import Foundation
import os

struct ReleasedParts: Sendable {
  let text: TextRope
  let synced: TextRope
  let roles: RoleRuns
  let syntax: SyntaxWorker?

  static func releaseInBackground(_ parcel: OSAllocatedUnfairLock<ReleasedParts?>) {
    DispatchQueue.global(qos: .utility).async { parcel.withLock { $0 = nil } }
  }
}
