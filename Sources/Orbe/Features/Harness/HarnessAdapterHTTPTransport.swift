import Darwin
import Foundation

/// HTTPS 限定・サイズ上限付きストリーミング転送を担う純 I/O プロトコル。
/// SHA-256 検証は転送後に `HarnessAdapterIntegrity` で独立実行する。
protocol HarnessAdapterHTTPTransport: Sendable {
  func fetchData(from url: URL, maxBytes: Int64) async throws -> Data
  func downloadFile(
    from url: URL,
    to destination: URL,
    maxBytes: Int64,
    onProgress: @escaping @Sendable (HarnessAdapterTransferProgress) -> Void
  ) async throws -> Int64
}

/// テスト隔離用の HTTP 転送生成点。
enum HarnessAdapterHTTPTransportFactory {
  nonisolated(unsafe) static var makeOverride: (() -> any HarnessAdapterHTTPTransport)?

  static func make() -> any HarnessAdapterHTTPTransport {
    makeOverride?() ?? URLSessionHarnessAdapterHTTPTransport()
  }
}

/// テスト環境で外部ネットワーク通信を遮断する転送実装。
struct BlockedHarnessAdapterHTTPTransport: HarnessAdapterHTTPTransport {
  func fetchData(from url: URL, maxBytes: Int64) async throws -> Data {
    throw HarnessAdapterError.networkBlockedInTest
  }

  func downloadFile(
    from url: URL,
    to destination: URL,
    maxBytes: Int64,
    onProgress: @escaping @Sendable (HarnessAdapterTransferProgress) -> Void
  ) async throws -> Int64 {
    throw HarnessAdapterError.networkBlockedInTest
  }
}

/// `URLSession`（`ephemeral`・キャッシュ/Cookie/資格情報無効）による HTTPS 転送実装。
final class URLSessionHarnessAdapterHTTPTransport: HarnessAdapterHTTPTransport,
  @unchecked Sendable
{
  static let defaultMaxDataBytes: Int64 = 4 * 1024 * 1024
  static let defaultMaxDownloadBytes: Int64 = 1 << 30
  static let maxRedirects = 8
  static let fetchRequestTimeout: TimeInterval = 15
  static let fetchResourceTimeout: TimeInterval = 30
  static let downloadRequestTimeout: TimeInterval = 30
  static let downloadResourceTimeout: TimeInterval = 600

  typealias ConfigurationFactory =
    @Sendable (_ requestTimeout: TimeInterval, _ resourceTimeout: TimeInterval) ->
    URLSessionConfiguration

  enum TransferResult: Sendable {
    case data(Data)
    case bytes(Int64)
  }

  private let configurationFactory: ConfigurationFactory
  private let redirectLimit: Int

  init(
    configurationFactory: @escaping ConfigurationFactory = {
      URLSessionHarnessAdapterHTTPTransport.makeEphemeralConfiguration(
        requestTimeout: $0, resourceTimeout: $1)
    },
    maxRedirects: Int = URLSessionHarnessAdapterHTTPTransport.maxRedirects
  ) {
    self.configurationFactory = configurationFactory
    self.redirectLimit = maxRedirects
  }

  static func makeEphemeralConfiguration(
    requestTimeout: TimeInterval,
    resourceTimeout: TimeInterval
  ) -> URLSessionConfiguration {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    config.httpShouldSetCookies = false
    config.httpCookieAcceptPolicy = .never
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.waitsForConnectivity = false
    config.timeoutIntervalForRequest = requestTimeout
    config.timeoutIntervalForResource = resourceTimeout
    return config
  }

  func fetchData(from url: URL, maxBytes: Int64) async throws -> Data {
    let validated = try HarnessAdapterURLPolicy.validateHTTPS(url)
    let config = configurationFactory(Self.fetchRequestTimeout, Self.fetchResourceTimeout)
    let delegate = HarnessAdapterHTTPTransferDelegate(
      mode: .memory,
      maxBytes: maxBytes,
      redirectLimit: redirectLimit,
      requestTimeout: Self.fetchRequestTimeout
    )
    let result = try await runTransfer(url: validated, config: config, delegate: delegate)
    guard case .data(let data) = result else {
      throw HarnessAdapterError.networkError("予期しない転送結果です")
    }
    return data
  }

  func downloadFile(
    from url: URL,
    to destination: URL,
    maxBytes: Int64,
    onProgress: @escaping @Sendable (HarnessAdapterTransferProgress) -> Void
  ) async throws -> Int64 {
    let validated = try HarnessAdapterURLPolicy.validateHTTPS(url)
    let fd = Darwin.open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else {
      throw HarnessAdapterError.ioFailure(
        "ダウンロード先ファイルを作成できません（\(String(cString: strerror(errno)))）")
    }
    let config = configurationFactory(Self.downloadRequestTimeout, Self.downloadResourceTimeout)
    let delegate = HarnessAdapterHTTPTransferDelegate(
      mode: .file(destination: destination, fd: fd, onProgress: onProgress),
      maxBytes: maxBytes,
      redirectLimit: redirectLimit,
      requestTimeout: Self.downloadRequestTimeout
    )
    let result = try await runTransfer(url: validated, config: config, delegate: delegate)
    guard case .bytes(let count) = result else {
      throw HarnessAdapterError.networkError("予期しない転送結果です")
    }
    return count
  }

  private func runTransfer(
    url: URL,
    config: URLSessionConfiguration,
    delegate: HarnessAdapterHTTPTransferDelegate
  ) async throws -> TransferResult {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        delegate.start(url: url, configuration: config, continuation: continuation)
      }
    } onCancel: {
      delegate.cancelFromTask()
    }
  }
}
