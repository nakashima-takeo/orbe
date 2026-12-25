import CryptoKit

struct DiskSync {
  struct Snapshot {
    let text: TextRope
    let digest: SHA256Digest
    let hasBOM: Bool
  }

  enum Dirtiness {
    case synced
    case differs
    case checking
  }

  private(set) var snapshot: Snapshot
  private(set) var dirtiness = Dirtiness.synced

  init(_ snapshot: Snapshot) {
    self.snapshot = snapshot
  }

  var isDirty: Bool { dirtiness != .synced }

  mutating func sync(_ snapshot: Snapshot) {
    self.snapshot = snapshot
    dirtiness = .synced
  }

  mutating func textDidChange(length: Int) -> Bool {
    dirtiness = length == snapshot.text.length ? .checking : .differs
    return dirtiness == .checking
  }

  mutating func settle(_ outcome: ComparisonOutcome, version: Int) -> Bool {
    guard dirtiness == .checking, outcome.version == version else { return false }
    dirtiness = outcome.same ? .synced : .differs
    return outcome.same
  }

  mutating func releaseText() -> TextRope {
    defer {
      snapshot = Snapshot(text: TextRope(), digest: snapshot.digest, hasBOM: snapshot.hasBOM)
    }
    return snapshot.text
  }
}
