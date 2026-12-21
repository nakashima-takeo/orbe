import Foundation

enum HarnessTrustState: String, Equatable, Sendable {
  case trusted
  case untrusted
}

enum HarnessUntrustedReason: Equatable, Sendable {
  case notRecorded
  case digestChanged
}

enum HarnessSharedInstructionStatus: Equatable, Sendable {
  case skippedCliNative
  case repositoryUnresolved
  case absent
  case loaded(
    content: String,
    digestSHA256: String,
    trustState: HarnessTrustState,
    untrustedReason: HarnessUntrustedReason?
  )
  case invalid(diagnostic: HarnessExtensionDiagnostic)

  var content: String? {
    if case .loaded(let content, _, _, _) = self { return content }
    return nil
  }

  var digestSHA256: String? {
    if case .loaded(_, let digest, _, _) = self { return digest }
    return nil
  }
}

/// 全 CLI 横断のチーム共有ファイル評価結果（設定画面・バッジ用）。
struct HarnessSharedInstructionEntry: Equatable, Sendable {
  let file: HarnessSharedInstructionFile
  let filePath: String?
  let policies: [HarnessAgentKind: HarnessResolvedSharedPolicy]
  let status: HarnessSharedInstructionStatus
  let canTrust: Bool

  var anyOrbeAppend: Bool {
    policies.values.contains { $0.mode == .orbeAppend }
  }

  var content: String? {
    status.content
  }

  var digestSHA256: String? {
    status.digestSHA256
  }

  var isUntrustedForBadge: Bool {
    guard anyOrbeAppend, case .loaded(_, _, .untrusted, _) = status else { return false }
    return true
  }
}

/// 全 CLI 横断のチーム共有ファイル評価スナップショット（常に `[CLAUDE.md, AGENTS.md]` 順）。
struct HarnessSharedInstructionsSnapshot: Equatable, Sendable {
  let repositoryTarget: HarnessRepositoryTarget?
  let isConfigAvailable: Bool
  let configUnavailableReason: String?
  let entries: [HarnessSharedInstructionEntry]

  var untrustedCount: Int {
    entries.filter(\.isUntrustedForBadge).count
  }
}

/// 単一 CLI 向けのチーム共有ファイル評価結果（プロンプト合成・プレビュー用）。
struct HarnessCLISharedInstructionEntry: Equatable, Sendable {
  let file: HarnessSharedInstructionFile
  let filePath: String?
  let agent: HarnessAgentKind
  let policy: HarnessResolvedSharedPolicy
  let status: HarnessSharedInstructionStatus
  let canTrust: Bool

  var digestSHA256: String? {
    status.digestSHA256
  }

  var includedContent: String? {
    guard policy.mode == .orbeAppend,
      case .loaded(let content, _, .trusted, _) = status
    else {
      return nil
    }
    let trimmed = HarnessInstructionText.trimUnicodeWhitespace(content)
    return trimmed.isEmpty ? nil : trimmed
  }
}

/// 単一 CLI 向けのチーム共有ファイル評価スナップショット（常に `[CLAUDE.md, AGENTS.md]` 順）。
struct HarnessCLISharedInstructionsSnapshot: Equatable, Sendable {
  let agent: HarnessAgentKind
  let repositoryTarget: HarnessRepositoryTarget?
  let isConfigAvailable: Bool
  let configUnavailableReason: String?
  let entries: [HarnessCLISharedInstructionEntry]
}

/// worktree ルート直下の `CLAUDE.md` / `AGENTS.md` を `orbe-append` 対象に限り FD 閉じ込め単一読込し、
/// 生バイト SHA-256 信頼照合・UTF-8/NUL 検証・BOM 除去・改行正規化を行う。
enum HarnessSharedInstructionLoader {
  static func loadForCLI(
    _ kind: HarnessAgentKind,
    target: HarnessRepositoryTarget?,
    config: HarnessConfigSnapshot
  ) -> HarnessCLISharedInstructionsSnapshot {
    let scope = target?.scope
    let entries = HarnessSharedInstructionFile.allCases.map { file in
      let policy = config.resolveSharedInstructionPolicy(file: file, agent: kind, scope: scope)
      let evaluated = evaluateFile(
        file,
        shouldLoad: policy.mode == .orbeAppend,
        target: target,
        config: config
      )
      return HarnessCLISharedInstructionEntry(
        file: file,
        filePath: target.map { filePath(for: file, target: $0) },
        agent: kind,
        policy: policy,
        status: evaluated.status,
        canTrust: evaluated.canTrust
      )
    }
    return HarnessCLISharedInstructionsSnapshot(
      agent: kind,
      repositoryTarget: target,
      isConfigAvailable: config.isAvailable,
      configUnavailableReason: config.unavailableReason,
      entries: entries
    )
  }

  static func loadAll(
    target: HarnessRepositoryTarget?,
    config: HarnessConfigSnapshot
  ) -> HarnessSharedInstructionsSnapshot {
    let scope = target?.scope
    let entries = HarnessSharedInstructionFile.allCases.map { file in
      var policies: [HarnessAgentKind: HarnessResolvedSharedPolicy] = [:]
      for agent in HarnessAgentKind.allCases {
        policies[agent] = config.resolveSharedInstructionPolicy(
          file: file, agent: agent, scope: scope)
      }
      let shouldLoad = policies.values.contains { $0.mode == .orbeAppend }
      let evaluated = evaluateFile(
        file,
        shouldLoad: shouldLoad,
        target: target,
        config: config
      )
      return HarnessSharedInstructionEntry(
        file: file,
        filePath: target.map { filePath(for: file, target: $0) },
        policies: policies,
        status: evaluated.status,
        canTrust: evaluated.canTrust
      )
    }
    return HarnessSharedInstructionsSnapshot(
      repositoryTarget: target,
      isConfigAvailable: config.isAvailable,
      configUnavailableReason: config.unavailableReason,
      entries: entries
    )
  }

  static func loadAll(
    tabCwd: String?,
    workspaceRootPath: String,
    config: HarnessConfigSnapshot
  ) -> HarnessSharedInstructionsSnapshot {
    let target = HarnessRepositoryTarget.resolve(
      tabCwd: tabCwd,
      workspaceRootPath: workspaceRootPath
    )
    return loadAll(target: target, config: config)
  }

  @MainActor
  static func loadAll(
    tabCwd: String?,
    workspaceRootPath: String,
    configStore: HarnessConfigStore
  ) -> HarnessSharedInstructionsSnapshot {
    loadAll(tabCwd: tabCwd, workspaceRootPath: workspaceRootPath, config: configStore.snapshot())
  }

  private static func evaluateFile(
    _ file: HarnessSharedInstructionFile,
    shouldLoad: Bool,
    target: HarnessRepositoryTarget?,
    config: HarnessConfigSnapshot
  ) -> (status: HarnessSharedInstructionStatus, canTrust: Bool) {
    guard config.isAvailable else {
      return (.skippedCliNative, false)
    }
    guard let target else {
      return (.repositoryUnresolved, false)
    }
    guard shouldLoad else {
      return (.skippedCliNative, false)
    }
    return readAndVerify(file, target: target, config: config)
  }

  private static func readAndVerify(
    _ file: HarnessSharedInstructionFile,
    target: HarnessRepositoryTarget,
    config: HarnessConfigSnapshot
  ) -> (status: HarnessSharedInstructionStatus, canTrust: Bool) {
    let readResult: HarnessFileConfinement.ConfinedFileResult
    do {
      readResult = try HarnessFileConfinement.readConfinedFile(
        boundaryPath: target.worktreeRoot,
        relativePath: file.rawValue,
        maxBytes: HarnessInstructionText.maxBytes,
        exactCase: true
      )
    } catch HarnessFileConfinement.Failure.notFound {
      return (.absent, false)
    } catch let failure as HarnessFileConfinement.Failure {
      return (.invalid(diagnostic: .fromConfinement(failure)), false)
    } catch {
      return (.invalid(diagnostic: .fromConfinement(.unreadable)), false)
    }

    switch HarnessInstructionText.decodeSharedFile(data: readResult.data) {
    case .failure(let diagnostic):
      return (.invalid(diagnostic: diagnostic), false)
    case .success(let content):
      let recorded = config.trustedSharedInstructionDigest(scope: target.scope, file: file)
      if recorded == readResult.digestSHA256 {
        return (
          .loaded(
            content: content,
            digestSHA256: readResult.digestSHA256,
            trustState: .trusted,
            untrustedReason: nil
          ),
          false
        )
      }
      let reason: HarnessUntrustedReason = recorded == nil ? .notRecorded : .digestChanged
      return (
        .loaded(
          content: content,
          digestSHA256: readResult.digestSHA256,
          trustState: .untrusted,
          untrustedReason: reason
        ),
        true
      )
    }
  }

  private static func filePath(
    for file: HarnessSharedInstructionFile, target: HarnessRepositoryTarget
  ) -> String {
    target.worktreeRoot == "/"
      ? "/\(file.rawValue)"
      : "\(target.worktreeRoot)/\(file.rawValue)"
  }
}
