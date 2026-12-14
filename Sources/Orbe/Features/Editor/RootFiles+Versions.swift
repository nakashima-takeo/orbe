import Foundation
import OrbeEditorCore

/// 版の本文の語彙——関心の単位と版の状態、作業ツリーのサブモジュールが取り出しているコミット。
extension RootFiles {
  /// 関心の単位——根からの相対パスと版。
  struct Version: Hashable {
    let path: String
    let revision: Revision
  }

  /// 追う版。関心に入るのは index と HEAD だけ——根のサービスは、この 2 つの版の OID を引いて本文を取り直す。
  enum Revision: Hashable {
    case index
    case head
  }

  /// 版の本文の状態（OID ごとに決まる）。
  enum VersionState: Equatable {
    /// 本文（作業ツリーに出したときの姿）。
    case text(String)
    /// 作業ツリーに存在する `git add -N`。index に本文が無い状態として扱う。
    case intentToAdd
    /// サブモジュール（gitlink が指すコミット）。本文は取らない。
    case submodule(String)
    /// その版に無い（index に無い・競合中・初回コミット前の HEAD を含む。ファイルでもサブモジュールでもないものも）。
    case absent
    /// UTF-8 として読めない。
    case notText
    /// git から取れない（取り直しの上限に達した・OID の一覧を取れなかった・前の本文を持たない版で本文を取れなかった）。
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

  /// 確定した 1 版の本文と OID の組（部分操作の期待値構築用）。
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

  /// 取り終えた版。blob 解決済みの状態だけが blob OID を持つ。
  enum Settled {
    case text(String, oid: String)
    case notText(oid: String)
    /// `oid != nil` は取り直し上限に達して諦めた版、`oid == nil` は次の取り直しで再試行する一時失敗。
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

  /// 関心を申告した版の本文の状態（まだ取れていなければ nil）。
  func state(of version: Version) -> VersionState? {
    versions[version]?.state
  }

  /// 関心を申告した版の確定した本文と OID の組（まだ取れていなければ nil）。
  func versionSnapshot(of version: Version) -> VersionSnapshot? {
    versions[version]?.snapshot
  }

  /// 作業ツリーのサブモジュール `path`（根からの相対パス）が取り出しているコミット（→ `GitRepo.submoduleHead`。管理外なら
  /// nil）。
  func submoduleHead(of path: String, completion: @escaping (String?) -> Void) {
    guard let repo else { return completion(nil) }
    repo.submoduleHead(relativePath: path, completion: completion)
  }
}
