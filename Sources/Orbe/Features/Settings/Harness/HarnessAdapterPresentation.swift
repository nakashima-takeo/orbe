import Foundation

/// ACP アダプタ画面の表示整形・全 33 エラー日英ローカライズ・回復案内・手動導入案内。
enum HarnessAdapterPresentation {
  struct CopyGuide: Equatable {
    let title: String
    let displayValue: String
    let copyText: String
  }

  struct ManualGuide: Equatable {
    let copyGuide: CopyGuide?
    let notes: [String]
  }

  static func distributionLabel(_ distribution: HarnessAdapterDistribution) -> String {
    switch distribution {
    case .binary: "binary"
    case .npx: "npx"
    }
  }

  static func distributionLabel(_ distribution: HarnessManagedDistribution) -> String {
    switch distribution {
    case .binary: "binary"
    case .npx: "npx"
    }
  }

  static func sourceSummary(
    status: HarnessAdapterStatus,
    workspaceHasOverride: Bool,
    l10n: LocalizationStore
  ) -> String {
    if let source = status.activeSource, status.resolutionError == nil {
      switch source {
      case .custom:
        return l10n.string(
          workspaceHasOverride ? .harnessAdapterSourceCustomWs : .harnessAdapterSourceCustomGlobal)
      case .managed(let manifest):
        return l10n.format(
          .harnessAdapterSourceManaged, manifest.version.description,
          distributionLabel(manifest.distribution))
      case .shellPATH:
        return l10n.format(.harnessAdapterSourcePath, status.kind.defaultAdapterCommand)
      }
    }
    if let error = status.resolutionError {
      if case .adapterNotInstalled = error {
        return l10n.string(.harnessAdapterSourceMissing)
      }
      if case .noAdapterInstalled = error {
        return l10n.string(.harnessAdapterSourceMissing)
      }
      return l10n.string(.harnessAdapterSourceError)
    }
    return l10n.string(.harnessAdapterSourceMissing)
  }

  @MainActor
  static func registrySummary(
    kind: HarnessAgentKind,
    status: HarnessAdapterStatus,
    coordinator: HarnessAdapterCoordinator,
    l10n: LocalizationStore
  ) -> String {
    guard let snapshot = coordinator.registrySnapshot else {
      return coordinator.registryError != nil
        ? l10n.string(.harnessAdapterRegSummaryError)
        : l10n.string(.harnessAdapterRegSummaryUnchecked)
    }
    guard case .success(let entry) = snapshot.result(for: kind) else {
      return l10n.string(.harnessAdapterRegSummaryError)
    }
    switch status.updateState {
    case .updateAvailable(_, let latest):
      return l10n.format(.harnessAdapterRegSummaryUpdate, latest.description)
    case .upToDate(let version):
      return l10n.format(.harnessAdapterRegSummaryUpToDate, version.description)
    case .aheadOfRegistry(_, let latest):
      return l10n.format(.harnessAdapterRegSummaryAhead, latest.description)
    case nil:
      return l10n.format(.harnessAdapterRegSummaryAvail, entry.version.description)
    }
  }

  @MainActor
  static func detailCaption(
    kind: HarnessAgentKind,
    status: HarnessAdapterStatus,
    workspaceHasOverride: Bool,
    coordinator: HarnessAdapterCoordinator,
    l10n: LocalizationStore
  ) -> String {
    let source = sourceSummary(
      status: status, workspaceHasOverride: workspaceHasOverride, l10n: l10n)
    let registry = registrySummary(
      kind: kind, status: status, coordinator: coordinator, l10n: l10n)
    return l10n.format(.harnessAdapterCaptionFormat, source, registry)
  }

  static func progressText(
    for phase: HarnessAdapterProgress.Phase?, l10n: LocalizationStore
  ) -> String {
    guard let phase else { return l10n.string(.harnessAdapterProgPreparing) }
    switch phase {
    case .downloading(let received, let total):
      let receivedText = UpdateByteText.string(UInt64(max(0, received)))
      if let total, total > 0 {
        let totalText = UpdateByteText.string(UInt64(total))
        let ratio = min(1.0, max(0.0, Double(received) / Double(total)))
        let percent = Int((ratio * 100).rounded())
        return l10n.format(.harnessAdapterProgDlDet, receivedText, totalText, percent)
      }
      return l10n.format(.harnessAdapterProgDlIndet, receivedText)
    case .verifying:
      return l10n.string(.harnessAdapterProgVerifying)
    case .extracting(let done, let total):
      if let total, total > 0 {
        return l10n.format(.harnessAdapterProgExtractDet, done, total)
      }
      if done > 0 {
        return l10n.format(.harnessAdapterProgExtractCount, done)
      }
      return l10n.string(.harnessAdapterProgExtractStart)
    case .installingPackage:
      return l10n.string(.harnessAdapterProgNpm)
    case .activating:
      return l10n.string(.harnessAdapterProgActivating)
    case .removing:
      return l10n.string(.harnessAdapterProgRemoving)
    }
  }

  static func progressFraction(for phase: HarnessAdapterProgress.Phase?) -> Double? {
    guard let phase else { return nil }
    switch phase {
    case .downloading(let received, let total):
      guard let total, total > 0 else { return nil }
      return min(1.0, max(0.0, Double(received) / Double(total)))
    case .extracting(let done, let total):
      guard let total, total > 0 else { return nil }
      return min(1.0, max(0.0, Double(done) / Double(total)))
    case .verifying, .installingPackage, .activating, .removing:
      return nil
    }
  }

  static func noticeText(
    _ notice: HarnessAdapterCoordinator.Notice, l10n: LocalizationStore
  ) -> String {
    switch notice {
    case .installed(let version, let autoRetried):
      return l10n.format(
        autoRetried ? .harnessAdapterNoticeInstalledRetry : .harnessAdapterNoticeInstalled,
        version.description)
    case .updated(let version, let autoRetried):
      return l10n.format(
        autoRetried ? .harnessAdapterNoticeUpdatedRetry : .harnessAdapterNoticeUpdated,
        version.description)
    case .uninstalled:
      return l10n.string(.harnessAdapterNoticeUninstalled)
    case .cancelled:
      return l10n.string(.harnessAdapterNoticeCancelled)
    }
  }

  @MainActor
  static func formattedPath(_ path: String, kind: HarnessAgentKind) -> String {
    let abbreviated = HarnessSettingsContext.abbreviateHomePath(path)
    guard !kind.pathArguments.isEmpty else { return abbreviated }
    return "\(abbreviated) \(kind.pathArguments.joined(separator: " "))"
  }

  static func shortCommand(_ raw: String) -> String {
    HarnessTextSanitizer.sanitizeTitle(raw, limit: 64)
  }

  static func manualGuide(
    kind: HarnessAgentKind,
    registrySnapshot: HarnessRegistrySnapshot?,
    l10n: LocalizationStore
  ) -> ManualGuide {
    var notes: [String] = []
    switch kind {
    case .agy:
      notes.append(l10n.string(.harnessAdapterManualAgyNote))
    case .claude:
      notes.append(l10n.format(.harnessAdapterManualPathNote, kind.pathExecutable))
    case .codex:
      notes.append(l10n.format(.harnessAdapterManualPathNote, kind.pathExecutable))
      notes.append(l10n.string(.harnessAdapterManualCodexEnvNote))
    }

    guard let entry = registrySnapshot?.entry(for: kind) else {
      notes.append(l10n.string(.harnessAdapterManualUncheckedNote))
      return ManualGuide(copyGuide: nil, notes: notes)
    }

    switch entry.distribution {
    case .npx(let npx):
      let command = "npm install -g \(npx.pinnedPackage)"
      if let rawURL = (entry.websiteURL ?? entry.repositoryURL)?.absoluteString {
        let safeURL = redactURL(rawURL)
        if !safeURL.isEmpty {
          notes.append(l10n.format(.harnessAdapterManualURLNote, safeURL))
        }
      }
      return ManualGuide(
        copyGuide: CopyGuide(
          title: l10n.string(.harnessAdapterCopyCmdTitle),
          displayValue: command,
          copyText: command),
        notes: notes)
    case .binary:
      if let rawURL = (entry.websiteURL ?? entry.repositoryURL)?.absoluteString {
        let safeURL = redactURL(rawURL)
        if !safeURL.isEmpty {
          return ManualGuide(
            copyGuide: CopyGuide(
              title: l10n.string(.harnessAdapterCopyURLTitle),
              displayValue: safeURL,
              copyText: safeURL),
            notes: notes)
        }
      }
      return ManualGuide(copyGuide: nil, notes: notes)
    }
  }
}

extension HarnessAdapterPresentation {
  static func formattedError(_ error: HarnessAdapterError, l10n: LocalizationStore) -> String {
    let message = errorMessage(error, l10n: l10n)
    guard let recovery = recoveryHint(error, l10n: l10n) else { return message }
    return "\(message)\n\(recovery)"
  }

  static func errorMessage(_ error: HarnessAdapterError, l10n: LocalizationStore) -> String {
    if let message = primaryErrorMessage(error, l10n: l10n) {
      return message
    }
    return transferOrPackageErrorMessage(error, l10n: l10n)
  }

  static func recoveryHint(_ error: HarnessAdapterError, l10n: LocalizationStore) -> String? {
    switch error {
    case .unsupportedDistributionSwitch:
      l10n.string(.harnessAdapterRecDistSwitch)
    case .downgradeNotAllowed:
      l10n.string(.harnessAdapterRecDowngrade)
    case .missingNodeRuntime:
      l10n.string(.harnessAdapterRecNodeRuntime)
    case .missingNodeToolchain:
      l10n.string(.harnessAdapterRecNodeTools)
    case .corruptManagedAdapter:
      l10n.string(.harnessAdapterRecCorrupt)
    case .unsafeManagedPath:
      l10n.string(.harnessAdapterRecUnsafePath)
    case .invalidCustomCommand:
      l10n.string(.harnessAdapterRecInvalidCmd)
    case .unsupportedPlatform:
      l10n.string(.harnessAdapterRecPlatform)
    case .networkError, .httpError, .tooManyRedirects, .responseTooLarge, .checksumMismatch:
      l10n.string(.harnessAdapterRecRetryNetwork)
    case .packageInstallFailed, .invalidInstalledPackage:
      l10n.string(.harnessAdapterRecNpmFailed)
    case .ioFailure, .stateDirectoryUnavailable:
      l10n.string(.harnessAdapterRecIO)
    default:
      nil
    }
  }

  private static func primaryErrorMessage(
    _ error: HarnessAdapterError, l10n: LocalizationStore
  ) -> String? {
    switch error {
    case .stateDirectoryUnavailable:
      l10n.string(.harnessAdapterErrStateDir)
    case .networkBlockedInTest:
      l10n.string(.harnessAdapterErrTestBlocked)
    case .cancelled:
      l10n.string(.harnessAdapterErrCancelled)
    case .operationInProgress(let kind):
      l10n.format(.harnessAdapterErrInProgress, kind.rawValue)
    case .invalidCustomCommand(let kind, let detail):
      l10n.format(.harnessAdapterErrInvalidCmd, kind.rawValue, sanitizeDetail(detail))
    case .unsafeManagedPath(let detail):
      l10n.format(.harnessAdapterErrUnsafePath, sanitizeDetail(detail))
    case .corruptManagedAdapter(let kind, let detail):
      l10n.format(.harnessAdapterErrCorrupt, kind.rawValue, sanitizeDetail(detail))
    case .missingNodeRuntime(let kind):
      l10n.format(.harnessAdapterErrMissingNode, kind.rawValue)
    case .missingNodeToolchain(let missing):
      l10n.format(.harnessAdapterErrMissingTools, sanitizeDetail(missing.joined(separator: ", ")))
    case .noAdapterInstalled:
      l10n.string(.harnessAdapterErrNoneInstalled)
    case .adapterNotInstalled(let kind):
      l10n.format(.harnessAdapterErrNotInstalled, kind.rawValue)
    case .alreadyUpToDate(let kind, let installed, _):
      l10n.format(.harnessAdapterErrAlreadyUpToDate, kind.rawValue, installed.description)
    case .downgradeNotAllowed(let kind, let installed, let requested):
      l10n.format(
        .harnessAdapterErrDowngrade, kind.rawValue, installed.description, requested.description)
    case .unsupportedPlatform(let detail):
      l10n.format(.harnessAdapterErrPlatform, sanitizeDetail(detail))
    case .unsupportedDistribution(let kind):
      l10n.format(.harnessAdapterErrDist, kind.rawValue)
    case .unsupportedDistributionSwitch(let kind):
      l10n.format(.harnessAdapterErrDistSwitch, kind.rawValue)
    default:
      nil
    }
  }

  private static func transferOrPackageErrorMessage(
    _ error: HarnessAdapterError, l10n: LocalizationStore
  ) -> String {
    switch error {
    case .duplicateRegistryEntry(let id):
      l10n.format(.harnessAdapterErrDupRegistry, sanitizeDetail(id))
    case .missingRegistryEntry(let id):
      l10n.format(.harnessAdapterErrMissingRegistry, sanitizeDetail(id))
    case .invalidRegistryFormat(let detail):
      l10n.format(.harnessAdapterErrBadRegistry, sanitizeDetail(detail))
    case .insecureURL(let raw):
      l10n.format(.harnessAdapterErrInsecureURL, redactURL(raw))
    case .tooManyRedirects(let limit):
      l10n.format(.harnessAdapterErrRedirects, limit)
    case .httpError(let statusCode):
      l10n.format(.harnessAdapterErrHTTP, statusCode)
    case .responseTooLarge(let limitBytes):
      l10n.format(.harnessAdapterErrTooLarge, UpdateByteText.string(UInt64(max(0, limitBytes))))
    case .networkError(let detail):
      l10n.format(.harnessAdapterErrNetwork, sanitizeDetail(detail))
    case .checksumMismatch(let expected, let actual):
      l10n.format(.harnessAdapterErrChecksum, sanitizeDetail(expected), sanitizeDetail(actual))
    case .invalidChecksum(let detail):
      l10n.format(.harnessAdapterErrBadChecksum, sanitizeDetail(detail))
    case .invalidArchive(let detail):
      l10n.format(.harnessAdapterErrBadArchive, sanitizeDetail(detail))
    case .invalidRelativePath(let path):
      l10n.format(.harnessAdapterErrBadRelPath, sanitizeDetail(path))
    case .invalidEnvironmentVariable(let detail):
      l10n.format(.harnessAdapterErrBadEnv, sanitizeDetail(detail))
    case .invalidPackageSpec(let spec):
      l10n.format(.harnessAdapterErrBadPkgSpec, sanitizeDetail(spec))
    case .packageInstallFailed(let detail):
      l10n.format(.harnessAdapterErrNpmFailed, sanitizeDetail(detail))
    case .invalidInstalledPackage(let detail):
      l10n.format(.harnessAdapterErrBadInstalledPkg, sanitizeDetail(detail))
    case .ioFailure(let detail):
      l10n.format(.harnessAdapterErrIO, sanitizeDetail(detail))
    default:
      l10n.format(.harnessAdapterErrIO, sanitizeDetail(error.localizedDescription))
    }
  }

  private static func sanitizeDetail(_ raw: String) -> String {
    HarnessTextSanitizer.sanitizeTitle(raw, limit: HarnessTextSanitizer.maxToolTitleLimit)
  }

  private static func redactURL(_ raw: String) -> String {
    HarnessAdapterURLPolicy.redactForError(raw, limit: HarnessTextSanitizer.maxToolTitleLimit)
  }
}
