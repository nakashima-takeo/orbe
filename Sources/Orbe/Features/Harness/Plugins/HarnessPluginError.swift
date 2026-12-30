import Foundation

enum HarnessPluginError: Error, LocalizedError, Equatable, Sendable {
  case unavailable
  case cancelled
  case unsupportedURL
  case repositoryNotAccessible
  case unknownHostKey
  case git(String)
  case noResponse
  case refNotFound(String)
  case noPlugin
  case marketplaceFolder
  case invalidMarketplace(String)
  case notMarketplace
  case itemNotFound(String)
  case itemUnavailable(String, HarnessMarketplaceChoice.Obstacle)
  case alreadyRegistered(String)
  case invalidPlugin(String)
  case registrationChanged(String)
  case notRegistered(String)
  case notUpdatable(String)
  case storage(String)
  case saveFailed(String)

  var errorDescription: String? { message(.ja) }

  func message(_ language: Language) -> String {
    let string = { (key: L10nKey) in L10n.string(key, language) }
    let format = { (key: L10nKey, detail: String) in
      L10n.format(key, language, Self.shown(detail))
    }
    return switch self {
    case .unavailable: string(.harnessPluginErrUnavailable)
    case .cancelled: string(.harnessPluginErrCancelled)
    case .unsupportedURL: string(.harnessPluginErrUnsupportedURL)
    case .repositoryNotAccessible: string(.harnessPluginErrRepository)
    case .unknownHostKey: string(.editorScmFailureHostKey)
    case .noResponse: string(.gitTimedOut)
    case .refNotFound(let name): format(.harnessPluginErrRef, name)
    case .noPlugin: string(.harnessPluginErrNoPlugin)
    case .marketplaceFolder: string(.harnessPluginErrMarketplaceFolder)
    case .invalidMarketplace(let path): format(.harnessPluginErrInvalidMarketplace, path)
    case .notMarketplace: string(.harnessPluginErrNotMarketplace)
    case .itemNotFound(let name): format(.harnessPluginErrItemNotFound, name)
    case .itemUnavailable(let name, let obstacle):
      "\(Self.shown(name)): \(obstacle.message(language))"
    case .alreadyRegistered(let id): format(.harnessPluginErrAlreadyRegistered, id)
    case .invalidPlugin(let detail): format(.harnessPluginErrInvalidPlugin, detail)
    case .registrationChanged(let id): format(.harnessPluginErrRegistrationChanged, id)
    case .notRegistered(let id): format(.harnessPluginErrNotRegistered, id)
    case .notUpdatable(let id): format(.harnessPluginErrNotUpdatable, id)
    case .storage(let detail): format(.harnessPluginErrStorage, detail)
    case .git(let detail), .saveFailed(let detail): Self.shown(detail)
    }
  }

  static func normalized(_ error: Error) -> Self {
    switch error {
    case let error as Self: error
    case is CancellationError: .cancelled
    case let failure as HarnessManagedDirectory.Failure:
      switch failure {
      case .unsafePath(let detail), .io(let detail): .storage(detail)
      case .cancelled: .cancelled
      }
    case let error as HarnessConfigStoreError: .saveFailed(error.localizedDescription)
    default: .storage(error.localizedDescription)
    }
  }

  private static func shown(_ detail: String) -> String {
    HarnessTextSanitizer.sanitizeTitle(detail, limit: HarnessTextSanitizer.maxToolTitleLimit)
  }
}
