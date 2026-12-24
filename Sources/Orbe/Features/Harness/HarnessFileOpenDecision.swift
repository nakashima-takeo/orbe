import Foundation

/// ハーネスのログと回答の本文から、ファイルを開く要求。
struct HarnessFileOpenRequest: Equatable, Sendable {
  /// ファイルの中の、見せる所。
  enum Position: Equatable, Sendable {
    /// 人が指した行。
    case pointed(Line)
    /// 人が行を指さずに開いたときに、Orbe が補った行。
    case suggested(Line)
    /// Markdown のファイルの見出し（書かれたままの、`#` より後ろ）。
    case heading(String)
  }

  enum Line: Equatable, Sendable {
    /// ファイル内の行。
    case file(UntrustedLink.LineTarget)
    /// diff の新しい側の行番号（断片の中の番号）と、断片の本文。
    case diff(number: Int, newText: String)
  }

  /// 記録済みのパス、または実在確認が返した絶対パス。相対パスの基準は会話の `cwd`。
  let path: String
  let position: Position?
}

/// 開く前に人へ見せる確認。
struct HarnessFileConfirmation: Equatable {
  enum Subject: Equatable {
    case target(UntrustedLink.Target)
    /// 安全判定が開き先を決めなかったファイル。
    case unclassified(URL)
  }

  enum Reason: Equatable {
    case unclassified
    /// 作業場所の外の git リポジトリ・worktree にあるテキスト。
    case externalGitRepository
    case outsideWorkingLocation
  }

  let subject: Subject
  let url: URL
  let reason: Reason
}

/// 会話の作業場所を信頼境界とする、開く前の判定。安全判定の後ろに置き、安全判定が開かないものは境界の内でも開かない。
enum HarnessFileOpenDecision: Equatable {
  case open(UntrustedLink.Target)
  case confirm(HarnessFileConfirmation)
  case missing
  case block(UntrustedLink.BlockReason)

  static func decide(_ decision: UntrustedLink.Decision, cwd: String) -> HarnessFileOpenDecision {
    switch decision {
    case .block(.inaccessibleFile): return .missing
    case .block(let reason): return .block(reason)
    case .confirm(let url):
      let place = place(of: url, cwd: cwd)
      return .confirm(
        HarnessFileConfirmation(
          subject: .unclassified(url), url: url,
          reason: place == .inside ? .unclassified : .outsideWorkingLocation))
    case .allow(let target):
      let url = target.location
      let place = place(of: url, cwd: cwd)
      guard place != .inside else { return .open(target) }
      let isExternalText =
        if case .text = target { place == .externalRepository } else { false }
      return .confirm(
        HarnessFileConfirmation(
          subject: .target(target), url: url,
          reason: isExternalText ? .externalGitRepository : .outsideWorkingLocation))
    }
  }

  private enum Place {
    case inside
    case externalRepository
    case outside
  }

  /// 内は、`cwd` の worktree の根（git の外なら `cwd`）の配下で、かつ同じ worktree に属する場所。配下にある別の
  /// リポジトリや worktree は外。`cwd` が分からない、またはもう無ければ、すべて外。
  private static func place(of url: URL, cwd: String) -> Place {
    let path = GitWorktreeRoot.normalizedPath(url.path)
    let directory = url.hasDirectoryPath ? path : (path as NSString).deletingLastPathComponent
    let repository = GitWorktreeRoot.locate(cwd: directory)
    let ownRepository = GitWorktreeRoot.locate(cwd: cwd)
    // 消えたフォルダから求めた worktree の根は祖先にある別の checkout なので、一致しても内とみなさない。
    guard FileManager.default.fileExists(atPath: cwd), repository == ownRepository else {
      return repository == nil ? .outside : .externalRepository
    }
    let root = ownRepository ?? GitWorktreeRoot.normalizedPath(cwd)
    let isUnderRoot = path == root || path.hasPrefix(root == "/" ? root : root + "/")
    return isUnderRoot ? .inside : .outside
  }
}

extension UntrustedLink.Target {
  fileprivate var location: URL {
    switch self {
    case .url(let url), .text(let url, _), .typed(let url, _), .folder(let url): url
    }
  }
}
