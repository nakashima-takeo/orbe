import Foundation
import OrbeEditorCore

extension RootFiles {
  struct Version: Hashable {
    let path: String
    let revision: Revision
  }

  enum Revision: Hashable {
    case index
    case head
  }

  enum VersionState: Equatable {
    case text(String)
    case intentToAdd
    case submodule(String)
    case absent
    case notText
    case failed

    var text: String? {
      if case .text(let text) = self { return text }
      return nil
    }

    static func == (lhs: VersionState, rhs: VersionState) -> Bool {
      switch (lhs, rhs) {
      case (.text(let a), .text(let b)): a.utf8Equals(b)
      case (.intentToAdd, .intentToAdd), (.absent, .absent), (.notText, .notText),
        (.failed, .failed):
        true
      case (.submodule(let a), .submodule(let b)): a == b
      default: false
      }
    }
  }

  enum VersionSnapshot: Equatable {
    case absent
    case intentToAdd
    case text(String, oid: String)
    case unsupported

    static func == (lhs: VersionSnapshot, rhs: VersionSnapshot) -> Bool {
      switch (lhs, rhs) {
      case (.absent, .absent), (.intentToAdd, .intentToAdd), (.unsupported, .unsupported): true
      case (.text(let a, let aOid), .text(let b, let bOid)): aOid == bOid && a.utf8Equals(b)
      default: false
      }
    }
  }

  enum Settled {
    case text(String, oid: String)
    case notText(oid: String)
    case failed(oid: String?)
    case intentToAdd
    case submodule(String)
    case absent

    var blobOid: String? {
      switch self {
      case .text(_, let oid), .notText(let oid): oid
      case .failed(let oid): oid
      case .intentToAdd, .submodule, .absent: nil
      }
    }

    var state: VersionState {
      switch self {
      case .text(let text, _): .text(text)
      case .notText: .notText
      case .failed: .failed
      case .intentToAdd: .intentToAdd
      case .submodule(let commit): .submodule(commit)
      case .absent: .absent
      }
    }

    var snapshot: VersionSnapshot {
      switch self {
      case .text(let text, let oid): .text(text, oid: oid)
      case .intentToAdd: .intentToAdd
      case .absent: .absent
      case .notText, .failed, .submodule: .unsupported
      }
    }
  }

  func state(of version: Version) -> VersionState? {
    versions[version]?.state
  }

  func versionSnapshot(of version: Version) -> VersionSnapshot? {
    versions[version]?.snapshot
  }

  func submoduleHead(of path: String, completion: @escaping (String?) -> Void) {
    guard let repo else { return completion(nil) }
    repo.submoduleHead(relativePath: path, completion: completion)
  }
}
