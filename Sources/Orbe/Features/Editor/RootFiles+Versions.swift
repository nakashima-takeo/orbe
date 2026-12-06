import Foundation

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
    /// git から取れない（取り直しの上限に達した・まだ状態の無い版で OID の一覧か本文を取れなかった・「その版に無い」だった版で本文を取れなかった）。
    case failed

    var text: String? {
      if case .text(let text) = self { return text }
      return nil
    }
  }

  /// 確定した 1 版の本文と OID の組（部分操作の期待値構築用）。
  enum VersionSnapshot: Equatable {
    case absent
    case intentToAdd
    case text(String, oid: String)
    case unsupported
  }

  /// 関心を申告した版の本文の状態（まだ取れていなければ nil）。
  func state(of version: Version) -> VersionState? {
    versions[version]?.state
  }

  /// 関心を申告した版の確定した本文と OID の組（まだ取れていなければ nil）。
  func versionSnapshot(of version: Version) -> VersionSnapshot? {
    guard let settled = versions[version] else { return nil }
    switch settled.state {
    case .absent: return .absent
    case .intentToAdd: return .intentToAdd
    case .text(let text):
      guard let oid = settled.oid else { return .unsupported }
      return .text(text, oid: oid)
    case .submodule, .notText, .failed:
      return .unsupported
    }
  }

  /// 作業ツリーのサブモジュール `path`（根からの相対パス）が取り出しているコミット（→ `GitRepo.submoduleHead`。管理外なら
  /// nil）。
  func submoduleHead(of path: String, completion: @escaping (String?) -> Void) {
    guard let repo else { return completion(nil) }
    repo.submoduleHead(relativePath: path, completion: completion)
  }
}
