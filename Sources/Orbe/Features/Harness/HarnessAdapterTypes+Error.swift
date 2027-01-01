import Foundation

enum HarnessAdapterError: LogPublicError, LocalizedError, Equatable, Sendable {
  case stateDirectoryUnavailable
  case mutationUnavailable
  case networkBlockedInTest
  case cancelled
  case operationInProgress(HarnessAgentKind)
  case invalidCustomCommand(HarnessAgentKind, String)
  case unsafeManagedPath(String)
  case corruptManagedAdapter(HarnessAgentKind, String)
  case missingNodeRuntime(HarnessAgentKind)
  case missingNodeToolchain(missing: [String])
  case noAdapterInstalled
  case adapterNotInstalled(HarnessAgentKind)
  case alreadyUpToDate(HarnessAgentKind, installed: HarnessSemVer, requested: HarnessSemVer)
  case downgradeNotAllowed(HarnessAgentKind, installed: HarnessSemVer, requested: HarnessSemVer)
  case unsupportedPlatform(String)
  case unsupportedDistribution(HarnessAgentKind)
  case unsupportedDistributionSwitch(HarnessAgentKind)
  case duplicateRegistryEntry(String)
  case missingRegistryEntry(String)
  case invalidRegistryFormat(String)
  case insecureURL(String)
  case tooManyRedirects(Int)
  case httpError(statusCode: Int)
  case responseTooLarge(limitBytes: Int64)
  case networkError(String)
  case checksumMismatch(expected: String, actual: String)
  case invalidChecksum(String)
  case invalidArchive(String)
  case invalidRelativePath(String)
  case invalidEnvironmentVariable(String)
  case invalidPackageSpec(String)
  case packageInstallFailed(String)
  case invalidInstalledPackage(String)
  case ioFailure(String)

  var isMissingAdapter: Bool {
    switch self {
    case .adapterNotInstalled, .noAdapterInstalled: true
    default: false
    }
  }

  var focusKind: HarnessAgentKind? {
    switch self {
    case .adapterNotInstalled(let kind), .invalidCustomCommand(let kind, _),
      .corruptManagedAdapter(let kind, _), .missingNodeRuntime(let kind):
      kind
    default:
      nil
    }
  }

  var logPublicSummary: String {
    switch self {
    case .unsafeManagedPath: "unsafeManagedPath"
    case .corruptManagedAdapter(let kind, _): "corruptManagedAdapter(\(kind.rawValue))"
    case .adapterNotInstalled(let kind): "adapterNotInstalled(\(kind.rawValue))"
    case .missingNodeRuntime(let kind): "missingNodeRuntime(\(kind.rawValue))"
    case .ioFailure: "ioFailure"
    case .invalidRelativePath: "invalidRelativePath"
    case .cancelled: "cancelled"
    default: "adapterError"
    }
  }

  var errorDescription: String? {
    localizedMessage(.ja)
  }

  func localizedMessage(_ language: Language) -> String {
    let str: (L10nKey) -> String = { L10n.string($0, language) }
    let fmt: (L10nKey, [CVarArg]) -> String = {
      String(format: L10n.string($0, language), arguments: $1)
    }
    let s = Self.sanitizeErrorDetail
    switch self {
    case .stateDirectoryUnavailable: return str(.harnessAdapterErrStateDir)
    case .mutationUnavailable: return str(.harnessAdapterErrMutationUnavail)
    case .networkBlockedInTest: return str(.harnessAdapterErrTestBlocked)
    case .cancelled: return str(.harnessAdapterErrCancelled)
    case .operationInProgress(let k): return fmt(.harnessAdapterErrInProgress, [k.rawValue])
    case .invalidCustomCommand(let k, let d):
      return fmt(.harnessAdapterErrInvalidCmd, [k.rawValue, s(d)])
    case .unsafeManagedPath(let d): return fmt(.harnessAdapterErrUnsafePath, [s(d)])
    case .corruptManagedAdapter(let k, let d):
      return fmt(.harnessAdapterErrCorrupt, [k.rawValue, s(d)])
    case .missingNodeRuntime(let k): return fmt(.harnessAdapterErrMissingNode, [k.rawValue])
    case .missingNodeToolchain(let m):
      return fmt(.harnessAdapterErrMissingTools, [s(m.joined(separator: ", "))])
    case .noAdapterInstalled: return str(.harnessAdapterErrNoneInstalled)
    case .adapterNotInstalled(let k): return fmt(.harnessAdapterErrNotInstalled, [k.rawValue])
    case .alreadyUpToDate(let k, let i, _):
      return fmt(.harnessAdapterErrAlreadyUpToDate, [k.rawValue, i.description])
    case .downgradeNotAllowed(let k, let i, let r):
      return fmt(.harnessAdapterErrDowngrade, [k.rawValue, i.description, r.description])
    case .unsupportedPlatform(let d): return fmt(.harnessAdapterErrPlatform, [s(d)])
    case .unsupportedDistribution(let k): return fmt(.harnessAdapterErrDist, [k.rawValue])
    case .unsupportedDistributionSwitch(let k):
      return fmt(.harnessAdapterErrDistSwitch, [k.rawValue])
    case .duplicateRegistryEntry(let id): return fmt(.harnessAdapterErrDupRegistry, [s(id)])
    case .missingRegistryEntry(let id): return fmt(.harnessAdapterErrMissingRegistry, [s(id)])
    case .invalidRegistryFormat(let d): return fmt(.harnessAdapterErrBadRegistry, [s(d)])
    case .insecureURL(let raw):
      return fmt(.harnessAdapterErrInsecureURL, [Self.redactURLDetail(raw)])
    case .tooManyRedirects(let n): return fmt(.harnessAdapterErrRedirects, [n])
    case .httpError(let code): return fmt(.harnessAdapterErrHTTP, [code])
    case .responseTooLarge(let n):
      return fmt(.harnessAdapterErrTooLarge, [UpdateByteText.string(UInt64(max(0, n)))])
    case .networkError(let d): return fmt(.harnessAdapterErrNetwork, [s(d)])
    case .checksumMismatch(let e, let a): return fmt(.harnessAdapterErrChecksum, [s(e), s(a)])
    case .invalidChecksum(let d): return fmt(.harnessAdapterErrBadChecksum, [s(d)])
    case .invalidArchive(let d): return fmt(.harnessAdapterErrBadArchive, [s(d)])
    case .invalidRelativePath(let p): return fmt(.harnessAdapterErrBadRelPath, [s(p)])
    case .invalidEnvironmentVariable(let d): return fmt(.harnessAdapterErrBadEnv, [s(d)])
    case .invalidPackageSpec(let p): return fmt(.harnessAdapterErrBadPkgSpec, [s(p)])
    case .packageInstallFailed(let d): return fmt(.harnessAdapterErrNpmFailed, [s(d)])
    case .invalidInstalledPackage(let d): return fmt(.harnessAdapterErrBadInstalledPkg, [s(d)])
    case .ioFailure(let d): return fmt(.harnessAdapterErrIO, [s(d)])
    }
  }

  private static func sanitizeErrorDetail(_ raw: String) -> String {
    HarnessTextSanitizer.sanitizeTitle(raw, limit: HarnessTextSanitizer.maxToolTitleLimit)
  }

  private static func redactURLDetail(_ raw: String) -> String {
    HarnessAdapterURLPolicy.redactForError(raw, limit: HarnessTextSanitizer.maxToolTitleLimit)
  }
}
