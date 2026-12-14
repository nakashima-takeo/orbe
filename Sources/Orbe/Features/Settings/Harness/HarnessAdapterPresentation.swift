import Foundation

/// ACP アダプタ画面の表示整形・全 34 エラー日英ローカライズ・回復案内・手動導入案内。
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
      return l10n.string(
        error.isMissingAdapter ? .harnessAdapterSourceMissing : .harnessAdapterSourceError)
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
    let base: String =
      switch status.updateState {
      case .updateAvailable(_, let latest):
        l10n.format(.harnessAdapterRegSummaryUpdate, latest.description)
      case .upToDate(let version):
        l10n.format(.harnessAdapterRegSummaryUpToDate, version.description)
      case .aheadOfRegistry(_, let latest):
        l10n.format(.harnessAdapterRegSummaryAhead, latest.description)
      case nil:
        l10n.format(.harnessAdapterRegSummaryAvail, entry.version.description)
      }
    guard coordinator.registryError != nil else { return base }
    return "\(base) · \(l10n.string(.harnessAdapterRegCachedRecheckFail))"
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

  static let maxCommandPreviewScalars = 4_096

  static func shortCommand(_ raw: String) -> String {
    let result = HarnessTextSanitizer.sanitizeTitleResult(raw, limit: 64)
    guard result.truncated, !result.text.isEmpty else { return result.text }
    return result.text + "…"
  }

  static func formatCommandForPreview(
    _ raw: String,
    maxScalars: Int = maxCommandPreviewScalars
  ) -> HarnessSettingsContext.UntrustedDisplayPreview {
    let preview = HarnessSettingsContext.formatForUntrustedDisplay(
      raw, maxScalars: maxScalars, mode: .singleLineCommand)
    guard preview.truncated else { return preview }
    return HarnessSettingsContext.UntrustedDisplayPreview(
      text: preview.text + "…",
      truncated: true,
      containsHiddenCharacters: preview.containsHiddenCharacters)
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

    guard let registrySnapshot else {
      notes.append(l10n.string(.harnessAdapterManualUncheckedNote))
      return ManualGuide(copyGuide: nil, notes: notes)
    }
    guard let entry = registrySnapshot.entry(for: kind) else {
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
    error.localizedMessage(l10n.language)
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
    case .mutationUnavailable:
      l10n.string(.harnessAdapterRecMutationUnavail)
    case .networkBlockedInTest, .cancelled, .operationInProgress, .noAdapterInstalled,
      .adapterNotInstalled, .alreadyUpToDate, .unsupportedDistribution, .duplicateRegistryEntry,
      .missingRegistryEntry, .invalidRegistryFormat, .insecureURL, .invalidChecksum,
      .invalidArchive, .invalidRelativePath, .invalidEnvironmentVariable, .invalidPackageSpec:
      nil
    }
  }

  private static func redactURL(_ raw: String) -> String {
    HarnessAdapterURLPolicy.redactForError(raw, limit: HarnessTextSanitizer.maxToolTitleLimit)
  }
}
