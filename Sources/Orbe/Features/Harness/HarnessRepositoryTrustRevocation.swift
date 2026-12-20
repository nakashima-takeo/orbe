import Darwin
import Foundation

/// リポジトリ信頼を取り消す対象スコープの解決。登録済みスコープへの生 UTF-8 一致を最優先し、実在ディレクトリに限り
/// 3 点所有検証で解決し（リポジトリ内のサブディレクトリは worktree ルートのスコープになる）、不在パスに限り削除済みルートの
/// `<path>/.git` を 1 段だけ補う。直接一致・非ディレクトリ・不在パスは親ディレクトリの `.git` へ遡上しないため、指定と別の
/// リポジトリの信頼を取り消さない。
enum HarnessRepositoryTrustRevocation {
  enum Resolution: Equatable {
    case matched(HarnessRepositoryScope)
    /// 種別を省いた指定が複数の登録済みスコープに一致した。
    case ambiguous
    /// 取り消す信頼が無い。実在ディレクトリを解決できた場合だけ、そのスコープを添える。
    case notTrusted(resolvedScope: HarnessRepositoryScope?)
  }

  static func resolve(
    path: String, kind: HarnessRepositoryScopeKind?, trusted: Set<HarnessRepositoryScope>
  ) -> Resolution {
    let candidates = canonicalCandidates(path)
    let kinds: [HarnessRepositoryScopeKind] = kind.map { [$0] } ?? [.git, .directory]
    let direct = matches(
      candidates.flatMap { candidate in
        kinds.compactMap { HarnessRepositoryScope(kind: $0, path: candidate) }
      }, in: trusted)
    if let direct { return direct }

    var st = stat()
    if stat(path, &st) == 0 {
      guard st.st_mode & S_IFMT == S_IFDIR,
        let scope = HarnessRepositoryTarget.resolve(path: path)?.scope,
        kind == nil || scope.kind == kind
      else { return .notTrusted(resolvedScope: nil) }
      return trusted.contains(scope) ? .matched(scope) : .notTrusted(resolvedScope: scope)
    }
    guard kind == nil || kind == .git else { return .notTrusted(resolvedScope: nil) }
    let gitScopes = candidates.filter(isWorktreeRootCandidate).compactMap {
      HarnessRepositoryScope.gitCommonDir($0 + "/.git")
    }
    return matches(gitScopes, in: trusted) ?? .notTrusted(resolvedScope: nil)
  }

  /// `revoked` を取り消したあとも `path` に効く信頼。`path` が実在ディレクトリで、解決したスコープが `revoked` と別かつなお信頼済みのときだけ返す。
  static func stillTrustedScope(
    forPath path: String, revoked: HarnessRepositoryScope,
    remainingTrusted: Set<HarnessRepositoryScope>
  ) -> HarnessRepositoryScope? {
    var st = stat()
    guard stat(path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR,
      let scope = HarnessRepositoryTarget.resolve(path: path)?.scope,
      scope != revoked, remainingTrusted.contains(scope)
    else { return nil }
    return scope
  }

  /// `/` で終わる（ルート）でも `/.git` で終わるでもないパス。`/` と `.` は結合文字に吸収されないようバイトで見る。
  private static func isWorktreeRootCandidate(_ path: String) -> Bool {
    path.utf8.last != 0x2F && !path.utf8.reversed().starts(with: "/.git".utf8.reversed())
  }

  private static func matches(
    _ scopes: [HarnessRepositoryScope], in trusted: Set<HarnessRepositoryScope>
  ) -> Resolution? {
    let found = Set(scopes).intersection(trusted)
    guard let first = found.first else { return nil }
    return found.count == 1 ? .matched(first) : .ambiguous
  }

  /// 字句どおりのパス（末尾の `/` を除く）と、シンボリックリンクを展開した正準パス。重複は除く。
  private static func canonicalCandidates(_ path: String) -> [String] {
    var trimmed = Substring(path)
    while trimmed.utf8.count > 1, trimmed.utf8.last == 0x2F { trimmed = trimmed.dropLast() }
    let raw = [String(trimmed), HarnessRepositoryTarget.expandPathResolvingSymlinks(path)]
    var seen: [String] = []
    for candidate in raw.compactMap({ $0 }).map(HarnessRepositoryScope.canonicalizeMacOSPrefix)
    where HarnessRepositoryScope.isCanonicalScopePath(candidate)
      && !seen.contains(where: { $0.utf8.elementsEqual(candidate.utf8) })
    {
      seen.append(candidate)
    }
    return seen
  }
}
